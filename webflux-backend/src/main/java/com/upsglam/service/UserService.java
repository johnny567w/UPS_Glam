package com.upsglam.service;

import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.regex.Pattern;
import java.util.stream.Collectors;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Service;

import reactor.core.publisher.Mono;

/**
 * Usuarios: búsqueda, perfil público con contadores, seguir/dejar de seguir, listas de
 * seguidores/seguidos, sugerencias, edición del perfil propio y foto de perfil.
 * La tabla follows tiene RLS: solo puedes crear/borrar filas donde tú eres el seguidor.
 */
@Service
public class UserService {

    private static final Logger log = LoggerFactory.getLogger(UserService.class);
    private static final Pattern USERNAME = Pattern.compile("^[a-z0-9._]{3,30}$");
    private static final int MAX_AVATAR = 5 * 1024 * 1024;
    private static final String CARD = "id,username,display_name,avatar_url,bio";
    /** Hints de FK: follows tiene dos FK a profiles y posts se une a profiles también vía likes/comments. */
    private static final String PROFILE_SELECT = "select=" + CARD + ",created_at,"
            + "followers:follows!follows_following_id_fkey(count),"
            + "following:follows!follows_follower_id_fkey(count),"
            + "posts:posts!posts_user_id_fkey(count)";

    private final SupabaseClient sb;
    private final EventHub events;

    public UserService(SupabaseClient sb, EventHub events) {
        this.sb = sb;
        this.events = events;
    }

    /** Busca por usuario o nombre (sin distinguir mayúsculas). */
    public Mono<List<Map<String, Object>>> search(String uid, String token, String q) {
        String clean = q == null ? "" : q.trim().replaceAll("[^\\p{L}\\p{N} ._-]", "");
        if (clean.length() > 30) clean = clean.substring(0, 30);
        if (clean.isEmpty()) return suggestions(uid, token);
        String like = "*" + clean + "*";
        return sb.select("profiles", "select=" + CARD + "&or=(username.ilike." + like + ",display_name.ilike." + like + ")"
                        + "&id=neq." + uid + "&order=display_name.asc&limit=25", token)
                .flatMap(rows -> withFollowing(rows, uid, token));
    }

    /** Sugerencias: perfiles recientes que aún no sigues. */
    public Mono<List<Map<String, Object>>> suggestions(String uid, String token) {
        return followingIds(uid, token).flatMap(ids -> {
            String exclude = ids.isEmpty() ? uid : uid + "," + String.join(",", ids);
            return sb.select("profiles", "select=" + CARD + "&id=not.in.(" + exclude + ")&order=created_at.desc&limit=20", token);
        }).flatMap(rows -> withFollowing(rows, uid, token));
    }

    public Mono<Map<String, Object>> profile(String uid, String token, String id) {
        String pid = uuid(id);
        return sb.select("profiles", PROFILE_SELECT + "&id=eq." + pid, token)
                .flatMap(rows -> rows.isEmpty()
                        ? Mono.<Map<String, Object>>error(new ApiException(404, "USER_NOT_FOUND", "Usuario no encontrado"))
                        : Mono.just(rows.get(0)))
                .flatMap(p -> isFollowing(uid, pid, token).map(f -> {
                    Map<String, Object> out = flatten(p);
                    out.put("is_following", f);
                    out.put("is_me", uid.equals(pid));
                    return out;
                }));
    }

    public Mono<Map<String, Object>> follow(String uid, String token, String id, boolean on) {
        String pid = uuid(id);
        if (pid.equals(uid)) {
            return Mono.error(new ApiException(422, "CANNOT_FOLLOW_SELF", "No puedes seguirte a ti mismo"));
        }
        Mono<?> op = on
                ? sb.insert("follows", Map.of("follower_id", uid, "following_id", pid), token)
                        // 409: ya lo seguía (idempotente) o el usuario no existe (FK) -> se distingue abajo
                        .onErrorResume(e -> e instanceof ApiException a && a.status() == 409, e -> Mono.empty())
                : sb.delete("follows", "follower_id=eq." + uid + "&following_id=eq." + pid, token);
        return op.then(profile(uid, token, pid))
                .map(p -> {
                    Map<String, Object> out = Map.of("user_id", pid, "following", p.get("is_following"),
                            "followers_count", p.get("followers_count"));
                    events.publish("follow", Map.of("follower_id", uid, "following_id", pid,
                            "following", p.get("is_following"), "followers_count", p.get("followers_count")));
                    log.info("follow {} -> {} = {}", uid, pid, p.get("is_following"));
                    return out;
                });
    }

    /** followers = quienes siguen a id; following = a quienes sigue id. */
    public Mono<List<Map<String, Object>>> connections(String uid, String token, String id, boolean followers) {
        String pid = uuid(id);
        String q = followers
                ? "select=user:profiles!follows_follower_id_fkey(" + CARD + ")&following_id=eq." + pid
                : "select=user:profiles!follows_following_id_fkey(" + CARD + ")&follower_id=eq." + pid;
        return sb.select("follows", q + "&order=created_at.desc&limit=200", token)
                .map(rows -> rows.stream()
                        .map(r -> r.get("user") instanceof Map<?, ?> m ? new HashMap<String, Object>(cast(m)) : null)
                        .filter(m -> m != null).<Map<String, Object>>map(m -> m).toList())
                .flatMap(list -> withFollowing(list, uid, token));
    }

    /** Ids de los usuarios que sigue uid (para el feed "siguiendo"). */
    public Mono<List<String>> followingIds(String uid, String token) {
        return sb.select("follows", "select=following_id&follower_id=eq." + uid + "&limit=1000", token)
                .map(rows -> rows.stream().map(r -> String.valueOf(r.get("following_id"))).toList());
    }

    public Mono<Map<String, Object>> updateMe(String uid, String token, String displayName, String username, String bio) {
        Map<String, Object> patch = new HashMap<>();
        if (displayName != null) {
            String n = displayName.trim();
            if (n.isEmpty() || n.length() > 50) {
                return Mono.error(new ApiException(422, "INVALID_NAME", "El nombre debe tener entre 1 y 50 caracteres"));
            }
            patch.put("display_name", n);
        }
        if (username != null) {
            String u = username.trim().toLowerCase().replaceFirst("^@", "");
            if (u.isEmpty()) {
                patch.put("username", null);
            } else if (!USERNAME.matcher(u).matches()) {
                return Mono.error(new ApiException(422, "INVALID_USERNAME",
                        "El usuario debe tener de 3 a 30 caracteres: letras minúsculas, números, punto o guion bajo"));
            } else {
                patch.put("username", u);
            }
        }
        if (bio != null) {
            String b = bio.trim();
            if (b.length() > 150) {
                return Mono.error(new ApiException(422, "INVALID_BIO", "La biografía admite máximo 150 caracteres"));
            }
            patch.put("bio", b.isEmpty() ? null : b);
        }
        if (patch.isEmpty()) {
            return Mono.error(new ApiException(400, "BAD_REQUEST", "Nada que actualizar"));
        }
        return sb.update("profiles", "id=eq." + uid, patch, token)
                .onErrorMap(e -> e instanceof ApiException a && a.status() == 409,
                        e -> new ApiException(409, "USERNAME_TAKEN", "Ese nombre de usuario ya está en uso"))
                .then(profile(uid, token, uid));
    }

    /** Sube la foto de perfil (validada por cabecera real) al bucket público avatars/<uid>/. */
    public Mono<Map<String, Object>> uploadAvatar(String uid, String token, byte[] data) {
        String ext = JobService.extension(data);
        if (ext.equals("bin")) {
            return Mono.error(new ApiException(400, "INVALID_IMAGE", "La foto debe ser PNG, JPEG o WEBP"));
        }
        if (data.length > MAX_AVATAR) {
            return Mono.error(new ApiException(413, "FILE_TOO_LARGE", "La foto de perfil admite máximo 5 MB"));
        }
        String path = uid + "/" + System.currentTimeMillis() + "." + ext;
        String type = switch (ext) {
            case "png" -> "image/png";
            case "webp" -> "image/webp";
            default -> "image/jpeg";
        };
        return sb.upload("avatars", path, data, type, token)
                .then(Mono.defer(() -> sb.update("profiles", "id=eq." + uid,
                        Map.of("avatar_url", sb.publicUrl("avatars", path)), token)))
                .then(profile(uid, token, uid));
    }

    // ---------- util ----------

    private Mono<Boolean> isFollowing(String uid, String pid, String token) {
        if (uid.equals(pid)) return Mono.just(false);
        return sb.select("follows", "select=following_id&follower_id=eq." + uid + "&following_id=eq." + pid, token)
                .map(rows -> !rows.isEmpty());
    }

    private Mono<List<Map<String, Object>>> withFollowing(List<Map<String, Object>> rows, String uid, String token) {
        if (rows.isEmpty()) return Mono.just(rows);
        String ids = rows.stream().map(r -> String.valueOf(r.get("id"))).collect(Collectors.joining(","));
        return sb.select("follows", "select=following_id&follower_id=eq." + uid + "&following_id=in.(" + ids + ")", token)
                .map(f -> {
                    Set<Object> mine = f.stream().map(r -> r.get("following_id")).collect(Collectors.toSet());
                    return rows.stream().map(r -> {
                        Map<String, Object> out = new HashMap<>(r);
                        out.put("is_following", mine.contains(r.get("id")));
                        out.put("is_me", uid.equals(r.get("id")));
                        return out;
                    }).toList();
                });
    }

    private static Map<String, Object> flatten(Map<String, Object> p) {
        Map<String, Object> out = new HashMap<>(p);
        for (String k : List.of("followers", "following", "posts")) {
            out.put(k + "_count", count(p.get(k)));
            out.remove(k);
        }
        return out;
    }

    static long count(Object agg) {
        if (agg instanceof List<?> l && !l.isEmpty() && l.get(0) instanceof Map<?, ?> m && m.get("count") instanceof Number n) {
            return n.longValue();
        }
        return 0;
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> cast(Map<?, ?> m) {
        return (Map<String, Object>) m;
    }

    private static String uuid(String id) {
        try {
            return UUID.fromString(id == null ? "" : id.trim()).toString();
        } catch (IllegalArgumentException e) {
            throw new ApiException(400, "INVALID_ID", "Identificador inválido");
        }
    }
}
