package com.upsglam.web;

import java.util.HashMap;
import java.util.Map;

import org.springframework.core.io.buffer.DataBufferLimitException;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import org.springframework.web.server.ServerWebInputException;

import com.upsglam.service.ApiException;

@RestControllerAdvice
public class ApiExceptionHandler {

    private static final org.slf4j.Logger log = org.slf4j.LoggerFactory.getLogger(ApiExceptionHandler.class);

    @ExceptionHandler(ApiException.class)
    ResponseEntity<Map<String, Object>> api(ApiException e) {
        return body(e.status(), e.code(), e.getMessage(), e.metrics());
    }

    @ExceptionHandler(DataBufferLimitException.class)
    ResponseEntity<Map<String, Object>> tooLarge(DataBufferLimitException e) {
        log.warn("413 por límite de buffer: {}", e.getMessage());
        return body(413, "FILE_TOO_LARGE", "El archivo excede el tamaño máximo permitido", null);
    }

    @ExceptionHandler(ServerWebInputException.class)
    ResponseEntity<Map<String, Object>> badInput(ServerWebInputException e) {
        Throwable c = e.getCause();
        if (c instanceof DataBufferLimitException) {
            log.warn("413 por límite de buffer (input): {}", c.getMessage());
            return body(413, "FILE_TOO_LARGE", "El archivo excede el tamaño máximo permitido", null);
        }
        return body(400, "BAD_REQUEST", e.getReason() == null ? "Solicitud inválida" : e.getReason(), null);
    }

    private static ResponseEntity<Map<String, Object>> body(int status, String code, String detail, Object metrics) {
        Map<String, Object> b = new HashMap<>();
        b.put("error", code);
        b.put("detail", detail);
        b.put("status", "FAILED");
        b.put("metrics", metrics);
        return ResponseEntity.status(status).body(b);
    }
}
