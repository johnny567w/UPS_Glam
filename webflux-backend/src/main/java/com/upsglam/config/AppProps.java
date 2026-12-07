package com.upsglam.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

@ConfigurationProperties(prefix = "upsglam")
public record AppProps(
        String supabaseUrl,
        String supabaseKey,
        String gpuServiceUrl,
        int gpuTimeoutSeconds,
        int maxUploadMb) {

    public String supabaseBase() {
        return supabaseUrl.endsWith("/") ? supabaseUrl.substring(0, supabaseUrl.length() - 1) : supabaseUrl;
    }
}
