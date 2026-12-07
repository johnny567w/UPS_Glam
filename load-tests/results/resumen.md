# Resultados de la prueba de carga (k6)

Tiempos en milisegundos. *e2e* = POST /api/jobs + descarga del PNG desde Supabase Storage.

## Latencia y rendimiento por nivel

| Nivel | VUs | Solicitudes | Completados | Throughput (img/s) | e2e mediana | e2e P95 | POST P95 | Rechazo 429 | Otros errores | Integridad |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| calentamiento | 1 | 8 | 8 | 0.40 | 2,281.5 | 2,675.9 | 1,388.6 | 0.0 % | 0.0 % | 100.0 % |
| carga_baja | 2 | 35 | 35 | 0.78 | 2,045.0 | 2,807.3 | 1,187.3 | 0.0 % | 0.0 % | 100.0 % |
| carga_media | 4 | 70 | 70 | 1.56 | 2,099.0 | 2,628.2 | 1,283.1 | 0.0 % | 0.0 % | 100.0 % |
| carga_alta | 8 | 141 | 141 | 3.13 | 2,133.0 | 2,765.0 | 1,251.7 | 0.0 % | 0.0 % | 100.0 % |
| repeticion_media | 4 | 72 | 72 | 1.60 | 2,125.0 | 2,756.8 | 1,137.4 | 0.0 % | 0.0 % | 100.0 % |
| estres_12 | 12 | 97 | 96 | 4.80 | 2,140.5 | 2,681.2 | 1,294.9 | 1.0 % | 0.0 % | 100.0 % |
| estres_16 | 16 | 133 | 128 | 6.40 | 2,107.0 | 2,714.0 | 1,426.8 | 3.8 % | 0.0 % | 100.0 % |
| estres_24 | 24 | 201 | 201 | 10.05 | 1,997.0 | 2,760.0 | 1,238.6 | 0.0 % | 0.0 % | 100.0 % |
| estres_32 | 32 | 268 | 253 | 12.65 | 2,090.0 | 2,649.4 | 1,216.0 | 5.6 % | 0.0 % | 100.0 % |
| recuperacion | 2 | 36 | 36 | 0.80 | 2,060.0 | 2,601.8 | 1,192.4 | 0.0 % | 0.0 % | 100.0 % |

## Desglose por etapa (medianas)

| Nivel | Cola GPU | Kernels CUDA | Servicio GPU | Llamada backend→GPU | Storage | BD | Descarga cliente |
|---|---:|---:|---:|---:|---:|---:|---:|
| calentamiento | 0.09 | 2.84 | 14.5 | 24.7 | 280.2 | 181.1 | 1,399.7 |
| carga_baja | 0.08 | 2.84 | 12.9 | 18.2 | 276.8 | 175.7 | 1,191.8 |
| carga_media | 0.07 | 2.91 | 13.0 | 18.1 | 274.6 | 176.0 | 1,198.4 |
| carga_alta | 0.07 | 2.81 | 12.8 | 17.5 | 270.3 | 171.9 | 1,276.3 |
| repeticion_media | 0.07 | 2.95 | 13.4 | 17.9 | 270.0 | 174.2 | 1,201.8 |
| estres_12 | 0.08 | 3.08 | 14.3 | 18.8 | 276.0 | 171.0 | 1,216.1 |
| estres_16 | 0.08 | 2.73 | 14.9 | 19.3 | 278.2 | 169.9 | 1,162.1 |
| estres_24 | 0.08 | 2.78 | 13.2 | 17.5 | 268.9 | 169.5 | 1,157.2 |
| estres_32 | 0.07 | 3.05 | 14.8 | 18.6 | 270.5 | 167.8 | 1,205.8 |
| recuperacion | 0.07 | 2.84 | 13.4 | 17.4 | 274.6 | 171.4 | 1,228.0 |

## Desglose por etapa (P95)

| Nivel | Cola GPU | Kernels CUDA | Servicio GPU | Llamada backend→GPU | Storage | BD | Descarga cliente |
|---|---:|---:|---:|---:|---:|---:|---:|
| calentamiento | 0.13 | 2.98 | 377.0 | 388.3 | 391.1 | 192.9 | 1,670.3 |
| carga_baja | 0.13 | 2.97 | 19.3 | 30.5 | 490.9 | 194.6 | 1,790.8 |
| carga_media | 0.18 | 2.99 | 13.9 | 21.4 | 618.6 | 185.1 | 1,776.1 |
| carga_alta | 0.88 | 2.93 | 14.3 | 22.0 | 593.0 | 182.5 | 1,808.6 |
| repeticion_media | 0.11 | 3.09 | 14.1 | 19.4 | 570.4 | 186.1 | 1,840.8 |
| estres_12 | 5.12 | 3.17 | 24.6 | 33.9 | 564.2 | 181.8 | 1,747.0 |
| estres_16 | 4.96 | 3.51 | 23.3 | 39.6 | 722.9 | 185.1 | 1,798.5 |
| estres_24 | 3.07 | 3.54 | 26.3 | 64.0 | 593.4 | 185.6 | 1,771.6 |
| estres_32 | 7.47 | 3.44 | 31.1 | 43.3 | 549.1 | 176.9 | 1,783.4 |
| recuperacion | 0.11 | 2.94 | 14.0 | 18.5 | 590.4 | 188.9 | 1,597.4 |

**Repetibilidad:** la mediana e2e de la repetición (4 VUs) difiere +1.2 % de la carga media original.

**Punto de degradación** (criterio: P95 e2e > 3 × P95 de carga baja = 8,421.9 ms, o rechazo > 50 %): **no alcanzado**.
