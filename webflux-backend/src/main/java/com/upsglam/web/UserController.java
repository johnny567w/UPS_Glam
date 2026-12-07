package com.upsglam.web;

import java.util.List;
import java.util.Map;

import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import com.upsglam.service.UserService;

import reactor.core.publisher.Mono;

@RestController
@RequestMapping("/api/users")
public class UserController {

    private final UserService users;

    public UserController(UserService users) {
        this.users = users;
    }

    /** Búsqueda por usuario o nombre; sin q devuelve sugerencias (perfiles que aún no sigues). */
    @GetMapping
    Mono<List<Map<String, Object>>> search(@AuthenticationPrincipal Jwt jwt, @RequestParam(required = false) String q) {
        return users.search(jwt.getSubject(), jwt.getTokenValue(), q);
    }

    @GetMapping("/{id}")
    Mono<Map<String, Object>> profile(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return users.profile(jwt.getSubject(), jwt.getTokenValue(), id);
    }

    @PostMapping("/{id}/follow")
    Mono<Map<String, Object>> follow(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return users.follow(jwt.getSubject(), jwt.getTokenValue(), id, true);
    }

    @DeleteMapping("/{id}/follow")
    Mono<Map<String, Object>> unfollow(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return users.follow(jwt.getSubject(), jwt.getTokenValue(), id, false);
    }

    @GetMapping("/{id}/followers")
    Mono<List<Map<String, Object>>> followers(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return users.connections(jwt.getSubject(), jwt.getTokenValue(), id, true);
    }

    @GetMapping("/{id}/following")
    Mono<List<Map<String, Object>>> following(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        return users.connections(jwt.getSubject(), jwt.getTokenValue(), id, false);
    }
}
