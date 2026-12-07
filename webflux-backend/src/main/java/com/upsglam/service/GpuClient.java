package com.upsglam.service;

import java.time.Duration;
import java.util.Map;
import java.util.concurrent.TimeoutException;

import org.springframework.core.ParameterizedTypeReference;
import org.springframework.core.io.ByteArrayResource;
import org.springframework.http.MediaType;
import org.springframework.http.client.MultipartBodyBuilder;
import org.springframework.stereotype.Component;
import org.springframework.web.reactive.function.BodyInserters;
import org.springframework.web.reactive.function.client.WebClient;
import org.springframework.web.reactive.function.client.WebClientRequestException;

import com.upsglam.config.AppProps;

import org.springframework.http.client.reactive.ReactorClientHttpConnector;

import reactor.core.publisher.Mono;
import reactor.netty.http.client.HttpClient;
import reactor.netty.resources.ConnectionProvider;

/** Cliente no bloqueante del servicio Python/PyCUDA. La URL llega por GPU_SERVICE_URL (nunca fija en código). */
@Component
public class GpuClient {

    public record GpuResult(Map<String, Object> metrics, byte[] png) {}

    private static final ParameterizedTypeReference<Map<String, Object>> MAP = new ParameterizedTypeReference<>() {};

    private final WebClient web;
    private final Duration timeout;

    public GpuClient(AppProps props) {
        // uvicorn cierra conexiones inactivas a los 5 s; descartamos las nuestras antes para no reutilizar una ya cerrada.
        ConnectionProvider pool = ConnectionProvider.builder("gpu")
                .maxIdleTime(Duration.ofSeconds(3))
                .evictInBackground(Duration.ofSeconds(2))
                .build();
        this.web = WebClient.builder().baseUrl(props.gpuServiceUrl())
                .clientConnector(new ReactorClientHttpConnector(HttpClient.create(pool)))
                .codecs(c -> c.defaultCodecs().maxInMemorySize(40 * 1024 * 1024)) // resultado PNG
                .build();
        this.timeout = Duration.ofSeconds(props.gpuTimeoutSeconds());
    }

    public Mono<GpuResult> process(String requestId, byte[] data, String ext, String filter, String paramsJson) {
        MultipartBodyBuilder mb = new MultipartBodyBuilder();
        mb.part("file", new ByteArrayResource(data) {
            @Override public String getFilename() { return "upload." + ext; }
        }).contentType(mediaType(ext));
        mb.part("filter", filter);
        mb.part("params", paramsJson == null || paramsJson.isBlank() ? "{}" : paramsJson);

        return web.post().uri("/process")
                .header("X-Request-Id", requestId)
                .body(BodyInserters.fromMultipartData(mb.build()))
                .exchangeToMono(res -> {
                    if (res.statusCode().is2xxSuccessful()) {
                        return res.bodyToMono(MAP);
                    }
                    int s = res.statusCode().value();
                    return res.bodyToMono(MAP).defaultIfEmpty(Map.of()).flatMap(b -> Mono.error(new ApiException(
                            (s >= 500 && s != 503) ? 502 : s,
                            String.valueOf(b.getOrDefault("error", "GPU_ERROR")),
                            String.valueOf(b.getOrDefault("detail", "Error del servicio GPU")),
                            b.get("metrics"))));
                })
                .timeout(timeout)
                .flatMap(body -> web.get().uri(String.valueOf(body.get("result_url")))
                        .retrieve().bodyToMono(byte[].class)
                        .timeout(timeout)
                        .map(png -> {
                            @SuppressWarnings("unchecked")
                            Map<String, Object> m = (Map<String, Object>) body.get("metrics");
                            return new GpuResult(m, png);
                        }))
                .onErrorMap(TimeoutException.class, e -> new ApiException(504, "GPU_TIMEOUT", "El servicio GPU no respondió a tiempo"))
                .onErrorMap(WebClientRequestException.class, e -> new ApiException(502, "GPU_UNREACHABLE", "No se pudo conectar con el servicio GPU"));
    }

    public Mono<Map<String, Object>> health() {
        return web.get().uri("/health").retrieve().bodyToMono(MAP)
                .timeout(Duration.ofSeconds(3))
                .onErrorResume(e -> Mono.just(Map.of("status", "unreachable")));
    }

    private static MediaType mediaType(String ext) {
        return switch (ext) {
            case "png" -> MediaType.IMAGE_PNG;
            case "jpg" -> MediaType.IMAGE_JPEG;
            case "webp" -> MediaType.parseMediaType("image/webp");
            default -> MediaType.APPLICATION_OCTET_STREAM;
        };
    }
}
