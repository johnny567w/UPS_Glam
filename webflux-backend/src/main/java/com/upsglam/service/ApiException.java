package com.upsglam.service;

public class ApiException extends RuntimeException {
    private final int status;
    private final String code;
    private final transient Object metrics;

    public ApiException(int status, String code, String detail) {
        this(status, code, detail, null);
    }

    public ApiException(int status, String code, String detail, Object metrics) {
        super(detail);
        this.status = status;
        this.code = code;
        this.metrics = metrics;
    }

    public int status() { return status; }
    public String code() { return code; }
    public Object metrics() { return metrics; }
}
