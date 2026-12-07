package com.upsglam.service;

import java.time.Instant;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.regex.Pattern;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Service;

import reactor.core.publisher.Mono;

/**
 * Orquesta: validar filtro -> GPU (PyCUDA) -> subir original y resultado a Storage -> registrar en processing_jobs.
 * Correspondencia usuario <-> job <-> imágenes: el mismo UUID (jobId) es X-Request-Id hacia la GPU,
 * id de la fila y nombre de ambos archivos bajo la carpeta <user_id>/.
 */
@Service
public class JobService {

    private static final Logger log = LoggerFactory.getLogger(JobService.class);
    private static final Pattern FILTER_NAME = Pattern.compile("^[a-z_]{1,32}$");
    private static final String SELECT = "select=*,filters(name,display_name)";

    private final SupabaseClient sb;
    private final GpuClient gpu;

    public JobService(SupabaseClient sb, GpuClient gpu) {
        this.sb = sb;
        this.gpu = gpu;
    }

    public Mono<Map<String, Object>> create(String uid, String token, byte[] data, String filter, String paramsJson) {
        if (filter == null || !FILTER_NAME.matcher(filter).matches()) {
            return Mono.error(new ApiException(422, "INVALID_FILTER", "Nombre de filtro inválido"));
        }
        String jobId = UUID.randomUUID().toString();
        String ext = extension(data);

        return sb.select("filters", "name=eq." + filter + "&enabled=eq.true&select=id,name", token)
                .flatMap(rows -> rows.isEmpty()
                        ? Mono.<Map<String, Object>>error(new ApiException(422, "INVALID_FILTER", "Filtro '" + filter + "' no existe"))
                        : Mono.just(rows.get(0)))
                .flatMap(f -> {
                    Object filterId = f.get("id");
                    Map<String, Object> t = new HashMap<>();
                    return Mono.defer(() -> {
                                long t0 = System.nanoTime();
                                return gpu.process(jobId, data, ext, filter, paramsJson)
                                        .doOnNext(r -> t.put("gpu_call_ms", ms(t0)));
                            })
                            .flatMap(res -> persistSuccess(jobId, uid, token, filterId, data, ext, res, t))
                            .onErrorResume(ApiException.class, e -> persistFailure(jobId, uid, token, filterId, e));
                });
    }

    private Mono<Map<String, Object>> persistSuccess(String jobId, String uid, String token, Object filterId,
                                                     byte[] original, String ext, GpuClient.GpuResult res,
                                                     Map<String, Object> t) {
        String origPath = uid + "/" + jobId + "." + ext;
        String resPath = uid + "/" + jobId + ".png";
        Map<String, Object> m = res.metrics();

        Map<String, Object> row = new HashMap<>();
        row.put("id", jobId);
        row.put("user_id", uid);
        row.put("filter_id", filterId);
        row.put("params", m.getOrDefault("params", Map.of()));
        row.put("original_path", origPath);
        row.put("result_path", resPath);
        row.put("status", "COMPLETED");
        row.put("width", m.get("width"));
        row.put("height", m.get("height"));
        row.put("block_dim", m.get("block_dim"));
        row.put("grid_dim", m.get("grid_dim"));
        row.put("total_threads", m.get("total_threads"));
        row.put("gpu_time_ms", m.get("gpu_time_ms"));
        row.put("completed_at", Instant.now().toString());

        long[] mark = new long[1];
        return Mono.defer(() -> {
                    mark[0] = System.nanoTime();
                    return Mono.when(
                            sb.upload("originals", origPath, original, contentType(ext), token),
                            sb.upload("results", resPath, res.png(), "image/png", token));
                })
                .then(Mono.defer(() -> {
                    t.put("storage_ms", ms(mark[0]));
                    mark[0] = System.nanoTime();
                    return sb.insert("processing_jobs", row, token);
                }))
                .doOnNext(x -> t.put("db_ms", ms(mark[0])))
                .onErrorResume(e -> !(e instanceof ApiException),
                        e -> Mono.error(new ApiException(502, "PERSISTENCE_ERROR", "No se pudo guardar el resultado: " + e.getMessage())))
                // Ya está guardado como COMPLETED: si falla solo la URL firmada, no se reporta fallo.
                .flatMap(saved -> view(saved, token, true).onErrorResume(x -> Mono.just(withPublicUrl(saved))))
                .map(out -> {
                    // Tiempos por etapa (no se persisten): sirven para las pruebas de carga.
                    for (String k : List.of("gpu_time_ms", "queue_wait_ms", "service_ms")) {
                        if (m.get(k) != null) t.put(k, m.get(k));
                    }
                    out.put("timings", t);
                    return out;
                })
                .doOnSuccess(v -> log.info("job={} user={} filter={} COMPLETED gpu_time_ms={} total_threads={}",
                        jobId, uid, m.get("filter"), m.get("gpu_time_ms"), m.get("total_threads")));
    }

    /** Registra el fallo (mejor esfuerzo) y propaga el error original; nunca marca como exitoso. */
    private Mono<Map<String, Object>> persistFailure(String jobId, String uid, String token, Object filterId, ApiException e) {
        log.warn("job={} user={} FAILED code={} detail={}", jobId, uid, e.code(), e.getMessage());
        Map<String, Object> row = new HashMap<>();
        row.put("id", jobId);
        row.put("user_id", uid);
        row.put("filter_id", filterId);
        row.put("status", "FAILED");
        row.put("error", e.code() + ": " + e.getMessage());
        row.put("completed_at", Instant.now().toString());
        if (e.metrics() instanceof Map<?, ?> met) {
            // Solo valores realmente medidos; si no existen se dejan en null.
            for (String k : List.of("width", "height", "block_dim", "grid_dim", "total_threads", "gpu_time_ms")) {
                if (met.get(k) != null) row.put(k, met.get(k));
            }
        }
        return sb.insert("processing_jobs", row, token)
                .onErrorResume(x -> Mono.empty())
                .then(Mono.error(e));
    }

    public Mono<List<Map<String, Object>>> list(String token, int limit) {
        int l = Math.max(1, Math.min(limit, 100));
        return sb.select("processing_jobs", SELECT + "&order=created_at.desc&limit=" + l, token)
                .map(rows -> rows.stream().map(this::withPublicUrl).toList());
    }

    public Mono<Map<String, Object>> get(String token, String id) {
        try {
            UUID.fromString(id);
        } catch (IllegalArgumentException ex) {
            return Mono.error(new ApiException(400, "INVALID_ID", "Identificador inválido"));
        }
        return sb.select("processing_jobs", SELECT + "&id=eq." + id, token)
                .flatMap(rows -> rows.isEmpty()
                        ? Mono.<Map<String, Object>>error(new ApiException(404, "JOB_NOT_FOUND", "Trabajo no encontrado"))
                        : view(rows.get(0), token, true));
    }

    private Map<String, Object> withPublicUrl(Map<String, Object> row) {
        Map<String, Object> out = new HashMap<>(row);
        if (row.get("result_path") != null) {
            out.put("result_url", sb.publicUrl("results", String.valueOf(row.get("result_path"))));
        }
        return out;
    }

    private Mono<Map<String, Object>> view(Map<String, Object> row, String token, boolean withOriginal) {
        Map<String, Object> out = withPublicUrl(row);
        if (withOriginal && row.get("original_path") != null) {
            return sb.signedUrl("originals", String.valueOf(row.get("original_path")), 3600, token)
                    .map(u -> {
                        out.put("original_url", u);
                        return out;
                    });
        }
        return Mono.just(out);
    }

    private static double ms(long since) {
        return Math.round((System.nanoTime() - since) / 10_000.0) / 100.0;
    }

    static String extension(byte[] d) {
        if (d.length > 8 && (d[0] & 0xFF) == 0x89 && d[1] == 'P' && d[2] == 'N' && d[3] == 'G') return "png";
        if (d.length > 3 && (d[0] & 0xFF) == 0xFF && (d[1] & 0xFF) == 0xD8 && (d[2] & 0xFF) == 0xFF) return "jpg";
        if (d.length > 12 && d[0] == 'R' && d[1] == 'I' && d[2] == 'F' && d[3] == 'F' && d[8] == 'W' && d[9] == 'E') return "webp";
        return "bin";
    }

    private static String contentType(String ext) {
        return switch (ext) {
            case "png" -> "image/png";
            case "jpg" -> "image/jpeg";
            case "webp" -> "image/webp";
            default -> "application/octet-stream";
        };
    }
}
