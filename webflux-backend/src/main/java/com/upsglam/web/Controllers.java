package com.upsglam.web;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

import org.springframework.core.io.buffer.DataBufferUtils;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.codec.multipart.FilePart;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RequestPart;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

import com.upsglam.config.AppProps;
import com.upsglam.service.ApiException;
import com.upsglam.service.GpuClient;
import com.upsglam.service.JobService;
import com.upsglam.service.SupabaseClient;
import com.upsglam.service.UserService;

import reactor.core.publisher.Mono;

@RestController
@RequestMapping("/api")
public class Controllers {

    public record Credentials(String email, String password, String displayName) {}
    public record RefreshRequest(String refreshToken) {}
    public record ProfileUpdate(String displayName, String username, String bio) {}

    private final SupabaseClient sb;
    private final GpuClient gpu;
    private final JobService jobs;
    private final AppProps props;
    private final UserService users;

    public Controllers(SupabaseClient sb, GpuClient gpu, JobService jobs, AppProps props, UserService users) {
        this.sb = sb;
        this.gpu = gpu;
        this.jobs = jobs;
        this.props = props;
        this.users = users;
    }

    // ---------- salud ----------
    @GetMapping("/health")
    Mono<Map<String, Object>> health() {
        return gpu.health().map(g -> Map.of("status", "ok", "gpu", g));
    }

    // ---------- auth ----------
    @PostMapping("/auth/register")
    @ResponseStatus(HttpStatus.CREATED)
    Mono<Map<String, Object>> register(@RequestBody Credentials c) {
        requireCredentials(c);
        if (c.password().length() < 6) {
            return Mono.error(new ApiException(422, "WEAK_PASSWORD", "La contraseña debe tener al menos 6 caracteres"));
        }
        return sb.signUp(c.email().trim(), c.password(), c.displayName()).map(r -> {
            if (r.get("access_token") != null) return session(r);
            Map<String, Object> out = new HashMap<>();
            out.put("message", "Registro creado. Si la confirmación de correo está activa, revisa tu bandeja antes de iniciar sesión.");
            out.put("user", user(r));
            return out;
        });
    }

    @PostMapping("/auth/login")
    Mono<Map<String, Object>> login(@RequestBody Credentials c) {
        requireCredentials(c);
        return sb.signIn(c.email().trim(), c.password()).map(Controllers::session);
    }

    @PostMapping("/auth/refresh")
    Mono<Map<String, Object>> refresh(@RequestBody RefreshRequest r) {
        if (r == null || r.refreshToken() == null || r.refreshToken().isBlank()) {
            return Mono.error(new ApiException(400, "BAD_REQUEST", "refreshToken requerido"));
        }
        return sb.refresh(r.refreshToken()).map(Controllers::session);
    }

    @PostMapping("/auth/logout")
    Mono<Map<String, Object>> logout(@AuthenticationPrincipal Jwt jwt) {
        return sb.signOut(jwt.getTokenValue()).thenReturn(Map.of("message", "Sesión cerrada"));
    }

    // ---------- perfil propio ----------
    @GetMapping("/me")
    Mono<Map<String, Object>> me(@AuthenticationPrincipal Jwt jwt) {
        return users.profile(jwt.getSubject(), jwt.getTokenValue(), jwt.getSubject()).map(p -> {
            Map<String, Object> out = new HashMap<>(p);
            out.put("email", jwt.getClaimAsString("email"));
            return out;
        });
    }

    @PutMapping("/me")
    Mono<Map<String, Object>> updateMe(@AuthenticationPrincipal Jwt jwt, @RequestBody ProfileUpdate u) {
        if (u == null) return Mono.error(new ApiException(400, "BAD_REQUEST", "Nada que actualizar"));
        return users.updateMe(jwt.getSubject(), jwt.getTokenValue(), u.displayName(), u.username(), u.bio());
    }

    @PostMapping(value = "/me/avatar", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    Mono<Map<String, Object>> avatar(@AuthenticationPrincipal Jwt jwt, @RequestPart("file") FilePart file) {
        return DataBufferUtils.join(file.content(), props.maxUploadMb() * 1024 * 1024)
                .map(buf -> {
                    byte[] bytes = new byte[buf.readableByteCount()];
                    buf.read(bytes);
                    DataBufferUtils.release(buf);
                    return bytes;
                })
                .switchIfEmpty(Mono.error(new ApiException(400, "INVALID_IMAGE", "Archivo vacío")))
                .flatMap(bytes -> users.uploadAvatar(jwt.getSubject(), jwt.getTokenValue(), bytes));
    }

    // ---------- filtros ----------
    @GetMapping("/filters")
    Mono<List<Map<String, Object>>> filters(@AuthenticationPrincipal Jwt jwt) {
        return sb.select("filters", "enabled=eq.true&order=id.asc&select=*", jwt.getTokenValue());
    }

    // ---------- procesamiento ----------
    @PostMapping(value = "/jobs", consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    @ResponseStatus(HttpStatus.CREATED)
    Mono<Map<String, Object>> createJob(@AuthenticationPrincipal Jwt jwt,
                                        @RequestPart("file") FilePart file,
                                        @RequestPart("filter") String filter,
                                        @RequestPart(value = "params", required = false) String params) {
        int max = props.maxUploadMb() * 1024 * 1024;
        return DataBufferUtils.join(file.content(), max)
                .map(buf -> {
                    byte[] bytes = new byte[buf.readableByteCount()];
                    buf.read(bytes);
                    DataBufferUtils.release(buf);
                    return bytes;
                })
                .switchIfEmpty(Mono.error(new ApiException(400, "INVALID_IMAGE", "Archivo vacío")))
                .flatMap(bytes -> jobs.create(jwt.getSubject(), jwt.getTokenValue(), bytes, filter.trim(), params));
    }

    @GetMapping("/jobs")
    Mono<List<Map<String, Object>>> listJobs(@AuthenticationPrincipal Jwt jwt,
                                             @RequestParam(defaultValue = "50") int limit) {
        return jobs.list(jwt.getTokenValue(), limit);
    }

    @GetMapping("/jobs/{id}")
    Mono<Map<String, Object>> getJob(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return jobs.get(jwt.getTokenValue(), id);
    }

    // ---------- util ----------
    private static void requireCredentials(Credentials c) {
        if (c == null || c.email() == null || c.email().isBlank() || c.password() == null || c.password().isBlank()) {
            throw new ApiException(400, "BAD_REQUEST", "email y password son requeridos");
        }
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> user(Map<String, Object> r) {
        Map<String, Object> u = r.get("user") instanceof Map<?, ?> m ? (Map<String, Object>) m : r;
        Map<String, Object> out = new HashMap<>();
        out.put("id", u.get("id"));
        out.put("email", u.get("email"));
        return out;
    }

    private static Map<String, Object> session(Map<String, Object> r) {
        Map<String, Object> out = new HashMap<>();
        out.put("access_token", r.get("access_token"));
        out.put("refresh_token", r.get("refresh_token"));
        out.put("expires_in", r.get("expires_in"));
        out.put("token_type", r.get("token_type"));
        out.put("user", user(r));
        return out;
    }
}
