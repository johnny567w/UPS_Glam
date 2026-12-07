package com.upsglam.service;

import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.stream.Collectors;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Service;

import reactor.core.publisher.Mono;

/**
 * Módulo social: publicaciones, feed cronológico, likes y comentarios.
 * Las escrituras usan el JWT del usuario, así que la propiedad de cada recurso la garantiza
 * RLS en Postgres (un usuario no puede editar/borrar lo ajeno aunque llame directo a la API).
 * Cada cambio se difunde por {@link EventHub} para la actualización en tiempo real.
 */
@Service
public class SocialService {

    private static final Logger log = LoggerFactory.getLogger(SocialService.class);
    private static final int MAX_CAPTION = 2200;
    private static final int MAX_COMMENT = 500;

    /** Hint de FK: posts→profiles es ambiguo porque likes/comments también unen ambas tablas. */
    private static final String POST_SELECT = "select=id,caption,created_at,updated_at,user_id,job_id,"
            + "author:profiles!posts_user_id_fkey(id,display_name,username,avatar_url),"
            + "job:processing_jobs(result_path,width,height,gpu_time_ms,total_threads,block_dim,grid_dim,params,"
            + "filters(name,display_name)),likes(count),comments(count)";
    private static final String COMMENT_SELECT = "select=id,post_id,user_id,content,created_at,"
            + "author:profiles!comments_user_id_fkey(id,display_name,username,avatar_url)";

    private final SupabaseClient sb;
    private final EventHub events;
    private final UserService users;

    public SocialService(SupabaseClient sb, EventHub events, UserService users) {
        this.sb = sb;
        this.events = events;
        this.users = users;
    }

    // ---------- feed / publicaciones ----------

    /**
     * scope=following: publicaciones tuyas y de quienes sigues (Inicio).
     * scope=all: todas (Explorar). userId: solo las de ese usuario (perfil).
     */
    public Mono<List<Map<String, Object>>> feed(String uid, String token, int limit, String before, String userId, String scope) {
        if ("following".equals(scope) && (userId == null || userId.isBlank())) {
            return users.followingIds(uid, token).flatMap(ids -> {
                String authors = ids.isEmpty() ? uid : uid + "," + String.join(",", ids);
                return page(uid, token, limit, before, "&user_id=in.(" + authors + ")");
            });
        }
        String filter = (userId != null && !userId.isBlank()) ? "&user_id=eq." + uuid(userId) : "";
        return page(uid, token, limit, before, filter);
    }

    private Mono<List<Map<String, Object>>> page(String uid, String token, int limit, String before, String filter) {
        int l = Math.max(1, Math.min(limit, 50));
        StringBuilder q = new StringBuilder(POST_SELECT).append("&order=created_at.desc&limit=").append(l);
        if (before != null && !before.isBlank()) {
            try {
                q.append("&created_at=lt.").append(Instant.parse(before.trim()));
            } catch (DateTimeParseException e) {
                return Mono.error(new ApiException(400, "BAD_REQUEST", "'before' debe ser una fecha ISO-8601"));
            }
        }
        q.append(filter);
        return sb.select("posts", q.toString(), token).flatMap(rows -> decorate(rows, uid, token));
    }

    public Mono<Map<String, Object>> get(String uid, String token, String id) {
        return sb.select("posts", POST_SELECT + "&id=eq." + uuid(id), token)
                .flatMap(rows -> rows.isEmpty() ? Mono.error(notFound()) : decorate(rows, uid, token))
                .map(rows -> rows.get(0));
    }

    public Mono<Map<String, Object>> create(String uid, String token, String jobId, String caption) {
        Map<String, Object> row = new HashMap<>();
        row.put("user_id", uid);
        row.put("job_id", uuid(jobId));
        row.put("caption", caption(caption));
        return sb.insert("posts", row, token)
                .onErrorMap(ApiException.class, e -> switch (e.status()) {
                    case 409 -> new ApiException(409, "ALREADY_PUBLISHED", "Esta imagen ya fue publicada");
                    case 403, 401 -> new ApiException(403, "JOB_NOT_PUBLISHABLE",
                            "Solo puedes publicar tus propios procesamientos completados");
                    default -> e;
                })
                .flatMap(saved -> get(uid, token, String.valueOf(saved.get("id"))))
                .doOnNext(p -> {
                    log.info("post={} user={} job={} CREATED", p.get("id"), uid, jobId);
                    events.publish("post_created", Map.of("post_id", p.get("id"), "user_id", uid));
                });
    }

    public Mono<Map<String, Object>> updateCaption(String uid, String token, String id, String caption) {
        Map<String, Object> patch = new HashMap<>();
        patch.put("caption", caption(caption));
        patch.put("updated_at", Instant.now().toString());
        return sb.update("posts", "id=eq." + uuid(id), patch, token)
                .flatMap(rows -> rows.isEmpty() ? Mono.<Map<String, Object>>error(notFound()) : get(uid, token, id))
                .doOnNext(p -> {
                    Map<String, Object> ev = new HashMap<>();
                    ev.put("post_id", id);
                    ev.put("caption", p.get("caption")); // puede ser null si se borró el pie
                    events.publish("post_updated", ev);
                });
    }

    public Mono<Void> delete(String token, String id) {
        return sb.delete("posts", "id=eq." + uuid(id), token)
                .flatMap(rows -> rows.isEmpty() ? Mono.<Void>error(notFound()) : Mono.<Void>empty())
                .doOnSuccess(v -> events.publish("post_deleted", Map.of("post_id", id)));
    }

    // ---------- likes ----------

    public Mono<Map<String, Object>> like(String uid, String token, String postId, boolean on) {
        String pid = uuid(postId);
        Mono<?> op = on
                ? sb.insert("likes", Map.of("post_id", pid, "user_id", uid), token)
                        // 409 = ya tenía like: la operación es idempotente.
                        .onErrorResume(e -> e instanceof ApiException a && a.status() == 409, e -> Mono.empty())
                        .onErrorMap(e -> e instanceof ApiException a && (a.status() == 400 || a.status() == 403),
                                e -> notFound())
                : sb.delete("likes", "post_id=eq." + pid + "&user_id=eq." + uid, token);
        return op.then(sb.select("posts", "id=eq." + pid + "&select=likes(count)", token))
                .flatMap(rows -> rows.isEmpty() ? Mono.error(notFound()) : Mono.just(count(rows.get(0).get("likes"))))
                .map(n -> {
                    events.publish("like", Map.of("post_id", pid, "user_id", uid, "liked", on, "like_count", n));
                    return Map.<String, Object>of("post_id", pid, "liked", on, "like_count", n);
                });
    }

    // ---------- comentarios ----------

    public Mono<List<Map<String, Object>>> comments(String token, String postId) {
        return sb.select("comments", COMMENT_SELECT + "&post_id=eq." + uuid(postId) + "&order=created_at.asc&limit=200", token);
    }

    public Mono<Map<String, Object>> addComment(String uid, String token, String postId, String content) {
        String text = content == null ? "" : content.trim();
        if (text.isEmpty() || text.length() > MAX_COMMENT) {
            return Mono.error(new ApiException(422, "INVALID_COMMENT", "El comentario debe tener entre 1 y " + MAX_COMMENT + " caracteres"));
        }
        String pid = uuid(postId);
        return sb.insert("comments", Map.of("post_id", pid, "user_id", uid, "content", text), token)
                .onErrorMap(e -> e instanceof ApiException a && (a.status() == 400 || a.status() == 409), e -> notFound())
                .flatMap(saved -> sb.select("comments", COMMENT_SELECT + "&id=eq." + saved.get("id"), token))
                .map(rows -> rows.get(0))
                .doOnNext(c -> events.publish("comment_created", Map.of("post_id", pid, "comment", c)));
    }

    public Mono<Void> deleteComment(String token, String commentId) {
        return sb.delete("comments", "id=eq." + uuid(commentId), token)
                .flatMap(rows -> rows.isEmpty()
                        ? Mono.<Void>error(new ApiException(404, "COMMENT_NOT_FOUND", "Comentario no encontrado o no es tuyo"))
                        : Mono.<Void>fromRunnable(() -> events.publish("comment_deleted",
                                Map.of("post_id", rows.get(0).get("post_id"), "comment_id", commentId))));
    }

    // ---------- util ----------

    /** Agrega URL pública, contadores planos y si el usuario actual dio like. */
    private Mono<List<Map<String, Object>>> decorate(List<Map<String, Object>> rows, String uid, String token) {
        if (rows.isEmpty()) return Mono.just(rows);
        String ids = rows.stream().map(r -> String.valueOf(r.get("id"))).collect(Collectors.joining(","));
        return sb.select("likes", "select=post_id&user_id=eq." + uid + "&post_id=in.(" + ids + ")", token)
                .map(liked -> {
                    Set<Object> mine = liked.stream().map(r -> r.get("post_id")).collect(Collectors.toSet());
                    return rows.stream().map(r -> {
                        Map<String, Object> out = new HashMap<>(r);
                        out.put("like_count", count(r.get("likes")));
                        out.put("comment_count", count(r.get("comments")));
                        out.remove("likes");
                        out.remove("comments");
                        out.put("liked_by_me", mine.contains(r.get("id")));
                        out.put("is_mine", uid.equals(r.get("user_id")));
                        if (r.get("job") instanceof Map<?, ?> job && job.get("result_path") != null) {
                            out.put("result_url", sb.publicUrl("results", String.valueOf(job.get("result_path"))));
                        }
                        return out;
                    }).toList();
                });
    }

    /** PostgREST devuelve el agregado embebido como [{"count": n}]. */
    private static long count(Object agg) {
        if (agg instanceof List<?> l && !l.isEmpty() && l.get(0) instanceof Map<?, ?> m && m.get("count") instanceof Number n) {
            return n.longValue();
        }
        return 0;
    }

    private static String caption(String c) {
        if (c == null) return null;
        String t = c.trim();
        if (t.length() > MAX_CAPTION) {
            throw new ApiException(422, "INVALID_CAPTION", "El pie de foto admite máximo " + MAX_CAPTION + " caracteres");
        }
        return t.isEmpty() ? null : t;
    }

    private static String uuid(String id) {
        try {
            return UUID.fromString(id == null ? "" : id.trim()).toString();
        } catch (IllegalArgumentException e) {
            throw new ApiException(400, "INVALID_ID", "Identificador inválido");
        }
    }

    private static ApiException notFound() {
        return new ApiException(404, "POST_NOT_FOUND", "Publicación no encontrada o no es tuya");
    }
}
