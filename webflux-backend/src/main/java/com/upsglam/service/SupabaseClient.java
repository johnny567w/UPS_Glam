package com.upsglam.service;

import java.time.Duration;
import java.util.List;
import java.util.Map;

import org.springframework.core.ParameterizedTypeReference;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatusCode;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Component;
import org.springframework.web.reactive.function.client.ClientResponse;
import org.springframework.web.reactive.function.client.WebClient;

import com.upsglam.config.AppProps;

import reactor.core.publisher.Mono;

/**
 * Cliente reactivo de Supabase (Auth/GoTrue, PostgREST y Storage).
 * Las operaciones de datos usan el JWT del propio usuario, de modo que RLS de Postgres/Storage
 * se aplica siempre: el backend no necesita la service role key.
 */
@Component
public class SupabaseClient {

    private static final ParameterizedTypeReference<Map<String, Object>> MAP = new ParameterizedTypeReference<>() {};
    private static final ParameterizedTypeReference<List<Map<String, Object>>> LIST = new ParameterizedTypeReference<>() {};
    private static final Duration TIMEOUT = Duration.ofSeconds(30);
    private static final Duration UPLOAD_TIMEOUT = Duration.ofSeconds(60);

    private final WebClient web;
    private final String base;

    public SupabaseClient(AppProps props) {
        this.base = props.supabaseBase();
        this.web = WebClient.builder().baseUrl(base).defaultHeader("apikey", props.supabaseKey()).build();
    }

    // ---------- Auth ----------
    public Mono<Map<String, Object>> signUp(String email, String password, String displayName) {
        Map<String, Object> body = displayName == null || displayName.isBlank()
                ? Map.of("email", email, "password", password)
                : Map.of("email", email, "password", password, "data", Map.of("display_name", displayName));
        return retrieve(web.post().uri("/auth/v1/signup").contentType(MediaType.APPLICATION_JSON).bodyValue(body))
                .bodyToMono(MAP).timeout(TIMEOUT);
    }

    public Mono<Map<String, Object>> signIn(String email, String password) {
        return retrieve(web.post().uri("/auth/v1/token?grant_type=password").contentType(MediaType.APPLICATION_JSON)
                .bodyValue(Map.of("email", email, "password", password)))
                .bodyToMono(MAP).timeout(TIMEOUT);
    }

    public Mono<Map<String, Object>> refresh(String refreshToken) {
        return retrieve(web.post().uri("/auth/v1/token?grant_type=refresh_token").contentType(MediaType.APPLICATION_JSON)
                .bodyValue(Map.of("refresh_token", refreshToken)))
                .bodyToMono(MAP).timeout(TIMEOUT);
    }

    public Mono<Void> signOut(String token) {
        return retrieve(web.post().uri("/auth/v1/logout").header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .toBodilessEntity().timeout(TIMEOUT).then();
    }

    // ---------- PostgREST ----------
    public Mono<List<Map<String, Object>>> select(String table, String query, String token) {
        return retrieve(web.get().uri("/rest/v1/" + table + "?" + query).header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .bodyToMono(LIST).timeout(TIMEOUT);
    }

    public Mono<Map<String, Object>> insert(String table, Map<String, Object> row, String token) {
        return retrieve(web.post().uri("/rest/v1/" + table)
                .header(HttpHeaders.AUTHORIZATION, bearer(token))
                .header("Prefer", "return=representation")
                .header(HttpHeaders.ACCEPT, "application/vnd.pgrst.object+json")
                .contentType(MediaType.APPLICATION_JSON).bodyValue(row))
                .bodyToMono(MAP).timeout(TIMEOUT);
    }

    public Mono<List<Map<String, Object>>> update(String table, String query, Map<String, Object> patch, String token) {
        return retrieve(web.patch().uri("/rest/v1/" + table + "?" + query)
                .header(HttpHeaders.AUTHORIZATION, bearer(token))
                .header("Prefer", "return=representation")
                .contentType(MediaType.APPLICATION_JSON).bodyValue(patch))
                .bodyToMono(LIST).timeout(TIMEOUT);
    }

    /** Borra filas (RLS decide cuáles); devuelve las borradas, vacío si no existían o no eran del usuario. */
    public Mono<List<Map<String, Object>>> delete(String table, String query, String token) {
        return retrieve(web.delete().uri("/rest/v1/" + table + "?" + query)
                .header(HttpHeaders.AUTHORIZATION, bearer(token))
                .header("Prefer", "return=representation"))
                .bodyToMono(LIST).defaultIfEmpty(List.of()).timeout(TIMEOUT);
    }

    // ---------- Storage ----------
    public Mono<Void> upload(String bucket, String path, byte[] data, String contentType, String token) {
        return retrieve(web.post().uri("/storage/v1/object/" + bucket + "/" + path)
                .header(HttpHeaders.AUTHORIZATION, bearer(token))
                .header("x-upsert", "false")
                .contentType(MediaType.parseMediaType(contentType)).bodyValue(data))
                .toBodilessEntity().timeout(UPLOAD_TIMEOUT).then();
    }

    public Mono<String> signedUrl(String bucket, String path, int expiresSeconds, String token) {
        return retrieve(web.post().uri("/storage/v1/object/sign/" + bucket + "/" + path)
                .header(HttpHeaders.AUTHORIZATION, bearer(token))
                .contentType(MediaType.APPLICATION_JSON).bodyValue(Map.of("expiresIn", expiresSeconds)))
                .bodyToMono(MAP).timeout(TIMEOUT)
                .map(m -> base + "/storage/v1" + m.get("signedURL"));
    }

    public String publicUrl(String bucket, String path) {
        return base + "/storage/v1/object/public/" + bucket + "/" + path;
    }

    // ---------- util ----------
    private WebClient.ResponseSpec retrieve(WebClient.RequestHeadersSpec<?> req) {
        return req.retrieve().onStatus(HttpStatusCode::isError, this::toError);
    }

    private Mono<Throwable> toError(ClientResponse res) {
        int s = res.statusCode().value();
        return res.bodyToMono(String.class).defaultIfEmpty("").map(body -> {
            int out = (s == 400 || s == 401 || s == 403 || s == 404 || s == 409 || s == 422 || s == 429) ? s : 502;
            return new ApiException(out, "SUPABASE_ERROR", body.isBlank() ? "Error de Supabase (" + s + ")" : body);
        });
    }

    private static String bearer(String token) {
        return "Bearer " + token;
    }
}
