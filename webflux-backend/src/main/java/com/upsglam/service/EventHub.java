package com.upsglam.service;

import java.time.Duration;
import java.util.HashMap;
import java.util.Map;

import org.springframework.http.codec.ServerSentEvent;
import org.springframework.stereotype.Component;

import reactor.core.publisher.BufferOverflowStrategy;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Sinks;

/**
 * Difusión en tiempo real de eventos sociales (likes, comentarios, publicaciones) por SSE.
 * Todas las escrituras sociales pasan por este backend, así que un sink en memoria basta
 * para una sola instancia. Cada suscriptor tiene un búfer acotado: si un cliente lento
 * no consume, se descartan sus eventos más antiguos (backpressure) sin afectar a los demás.
 */
@Component
public class EventHub {

    private static final Duration HEARTBEAT = Duration.ofSeconds(20);

    private final Sinks.Many<Map<String, Object>> sink = Sinks.many().multicast().directBestEffort();

    public void publish(String type, Map<String, Object> data) {
        Map<String, Object> ev = new HashMap<>(data);
        ev.put("type", type);
        sink.tryEmitNext(ev);
    }

    public Flux<ServerSentEvent<Map<String, Object>>> stream() {
        Flux<ServerSentEvent<Map<String, Object>>> events = sink.asFlux()
                .onBackpressureBuffer(256, BufferOverflowStrategy.DROP_OLDEST)
                .map(e -> ServerSentEvent.<Map<String, Object>>builder(e).event(String.valueOf(e.get("type"))).build());
        // Comentario periódico: mantiene viva la conexión a través de proxies/túneles.
        Flux<ServerSentEvent<Map<String, Object>>> heartbeat = Flux.interval(HEARTBEAT)
                .map(i -> ServerSentEvent.<Map<String, Object>>builder().comment("ping").build());
        return Flux.merge(Flux.just(ServerSentEvent.<Map<String, Object>>builder().comment("conectado").build()),
                events, heartbeat);
    }
}
