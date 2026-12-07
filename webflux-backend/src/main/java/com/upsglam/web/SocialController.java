package com.upsglam.web;

import java.util.List;
import java.util.Map;

import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.codec.ServerSentEvent;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

import com.upsglam.service.EventHub;
import com.upsglam.service.SocialService;

import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

@RestController
@RequestMapping("/api")
public class SocialController {

    public record NewPost(String jobId, String caption) {}
    public record CaptionUpdate(String caption) {}
    public record NewComment(String content) {}

    private final SocialService social;
    private final EventHub events;

    public SocialController(SocialService social, EventHub events) {
        this.social = social;
        this.events = events;
    }

    /** Feed cronológico (más reciente primero). Paginación por cursor: before = created_at del último. */
    @GetMapping("/feed")
    Mono<List<Map<String, Object>>> feed(@AuthenticationPrincipal Jwt jwt,
                                         @RequestParam(defaultValue = "20") int limit,
                                         @RequestParam(required = false) String before,
                                         @RequestParam(required = false) String userId,
                                         @RequestParam(defaultValue = "all") String scope) {
        return social.feed(jwt.getSubject(), jwt.getTokenValue(), limit, before, userId, scope);
    }

    @PostMapping("/posts")
    @ResponseStatus(HttpStatus.CREATED)
    Mono<Map<String, Object>> create(@AuthenticationPrincipal Jwt jwt, @RequestBody NewPost p) {
        return social.create(jwt.getSubject(), jwt.getTokenValue(), p == null ? null : p.jobId(), p == null ? null : p.caption());
    }

    @GetMapping("/posts/{id}")
    Mono<Map<String, Object>> get(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return social.get(jwt.getSubject(), jwt.getTokenValue(), id);
    }

    @PutMapping("/posts/{id}")
    Mono<Map<String, Object>> update(@AuthenticationPrincipal Jwt jwt, @PathVariable String id, @RequestBody CaptionUpdate u) {
        return social.updateCaption(jwt.getSubject(), jwt.getTokenValue(), id, u == null ? null : u.caption());
    }

    @DeleteMapping("/posts/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    Mono<Void> delete(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return social.delete(jwt.getTokenValue(), id);
    }

    @PostMapping("/posts/{id}/like")
    Mono<Map<String, Object>> like(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return social.like(jwt.getSubject(), jwt.getTokenValue(), id, true);
    }

    @DeleteMapping("/posts/{id}/like")
    Mono<Map<String, Object>> unlike(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return social.like(jwt.getSubject(), jwt.getTokenValue(), id, false);
    }

    @GetMapping("/posts/{id}/comments")
    Mono<List<Map<String, Object>>> comments(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return social.comments(jwt.getTokenValue(), id);
    }

    @PostMapping("/posts/{id}/comments")
    @ResponseStatus(HttpStatus.CREATED)
    Mono<Map<String, Object>> comment(@AuthenticationPrincipal Jwt jwt, @PathVariable String id, @RequestBody NewComment c) {
        return social.addComment(jwt.getSubject(), jwt.getTokenValue(), id, c == null ? null : c.content());
    }

    @DeleteMapping("/comments/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    Mono<Void> deleteComment(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return social.deleteComment(jwt.getTokenValue(), id);
    }

    /** Tiempo real: Server-Sent Events con likes, comentarios y publicaciones nuevas/editadas/borradas. */
    @GetMapping(value = "/events", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    Flux<ServerSentEvent<Map<String, Object>>> events() {
        return events.stream();
    }
}
