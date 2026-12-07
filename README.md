# UPSGlam

Red social tipo Instagram con filtros procesados en GPU (PyCUDA). Plan y rúbrica en [PLAN_PROYECTO_UPSGLAM.md](PLAN_PROYECTO_UPSGLAM.md).

Hay dos formas de correrlo:

**A. Entrega final — todo en Docker Compose en un equipo con GPU** ([docker-compose.yml](docker-compose.yml), ver sección 0):
```
Flutter ──HTTP──► backend (WebFlux, :8080) ──► Supabase (Auth, Postgres, Storage, externo)
                       │
                       └── http://pycuda-service:8000 (red interna upsglam_net, sin puertos publicados)
                                 └─► GPU NVIDIA (reserva deploy.resources.devices)
```

**B. Despliegue actual del adelanto — híbrido** (servidor propio sin GPU + esta PC con GPU por Tailscale):
```
Flutter ──HTTPS──► upsglam.unrealsunset.win (túnel Cloudflare) ──► backend (servidor 100.65.10.103)
                                                                      └─► Tailscale ──► PyCUDA (PC Windows :8090)
```
El código es el mismo: solo cambia `GPU_SERVICE_URL`.

## Versiones usadas
| Componente | Versión |
|---|---|
| GPU / driver | GTX 1650 4 GB · 555.97 |
| CUDA Toolkit | 12.5 (nvcc 12.5.82) |
| Python / PyCUDA | 3.13 / 2026.1 · FastAPI 0.165 · Pillow 13 · NumPy 2.5 |
| Compilador host (nvcc) | MSVC 14.44 (VS 2022 BuildTools) |
| Java / Spring Boot | 25 / 4.2.0 (WebFlux, Security OAuth2 Resource Server) |
| Flutter / Dart | 3.50.0 / 3.14.0 |
| Docker / Compose (servidor) | 29.9.3 / v5.7.1 |
| Docker / Compose (PC con GPU) | Docker Desktop 29.9.3 / v5.7.0 sobre WSL 3.0.5 |
| Imagen base PyCUDA | `nvidia/cuda:12.5.1-devel-ubuntu24.04` (Python 3.12, gcc 13) |
| CPU / RAM / SO (PC con GPU) | AMD Ryzen 7 5800HS (8 núcleos / 16 hilos) · 15.4 GB · Windows 11 Pro 10.0.26300 |
| GPU (detalle) | NVIDIA GeForce GTX 1650 · 4096 MiB · compute capability 7.5 (Turing) |

## 0. Entrega final con Docker Compose (GPU)
Requisitos: driver NVIDIA instalado; en Linux, NVIDIA Container Toolkit; en Windows, Docker Desktop con WSL2 (la GPU se comparte automáticamente). Comprobar:
```bash
docker run --rm --gpus all nvidia/cuda:12.5.1-base-ubuntu24.04 nvidia-smi
```
Levantar:
```bash
cp .env.example .env          # SUPABASE_URL y SUPABASE_KEY (publishable). Nunca la service role key.
docker compose up -d --build  # la primera vez descarga la imagen CUDA y compila PyCUDA (imagen final ~11 GB)
docker compose ps             # upsglam_pycuda debe quedar (healthy) antes de que arranque el backend
docker compose logs -f
```
- `pycuda-service` **no publica puertos**: solo el backend lo alcanza por la red `upsglam_net` en `http://pycuda-service:8000`.
- El healthcheck del servicio GPU solo pasa si CUDA inicializó de verdad (`/health` → `status: ok`); el backend espera a eso (`depends_on: service_healthy`).
- Pruebas de kernels dentro del contenedor: `docker compose exec pycuda-service python -m pytest -q tests` (16 pruebas).
- Verificado en la PC con GTX 1650: los 6 filtros COMPLETED a través de `http://localhost:8080`, `NO_FACE` e `INVALID_IMAGE` correctos, logs del servicio GPU con el mismo `job` id que la fila en Postgres.
- La app se apunta a `http://<IP-del-equipo>:8080` desde **Ajustes** (sin recompilar).
- **Demostración desde el teléfono (red local):**
  1. Conectar el teléfono y la PC a la misma Wi-Fi.
  2. Obtener la IPv4 de la PC con `ipconfig`.
  3. Permitir el puerto 8080 en el Firewall de Windows (PowerShell como administrador): `New-NetFirewallRule -DisplayName "UPSGlam 8080" -Direction Inbound -Protocol TCP -LocalPort 8080 -Action Allow`.
  4. En la app, ir a **Ajustes** → `http://<IPv4>:8080`. La APK permite HTTP sin TLS (`usesCleartextTraffic`) justamente para este caso.

  En este modo el backend usa la GPU por nombre de servicio, como exige la rúbrica. La URL `https://upsglam.unrealsunset.win` es el despliegue híbrido de desarrollo.
- Modelo de datos (diagrama ER, restricciones y RLS): [docs/MODELO_DATOS.md](docs/MODELO_DATOS.md).

## 1. Supabase (una sola vez)
1. SQL Editor → pegar y ejecutar [supabase/schema.sql](supabase/schema.sql) (tablas, RLS, buckets, filtros iniciales) luego [supabase/002_social.sql](supabase/002_social.sql) (módulo social) [supabase/003_filtros_divertidos.sql](supabase/003_filtros_divertidos.sql) (3 filtros adicionales) y [supabase/004_seguidores.sql](supabase/004_seguidores.sql) (seguidores, biografía, foto de perfil y filtros básicos al máximo).
2. Authentication → Providers → Email: **desactivar "Confirm email"** para poder probar sin correo.
3. Solo se usa la *publishable key* (pública). **No** se usa la service role key; los datos se acceden con el JWT del usuario, así RLS siempre aplica.

## 2. Servicio PyCUDA (PC Windows)
```powershell
cd pycuda-service
.\test_windows.bat      # 6 pruebas de kernels en la GPU
.\run_windows.bat       # levanta http://0.0.0.0:8090
```
- `POST /process` (multipart: `file`, `filter`, `params` JSON; cabecera opcional `X-Request-Id`) → `job_id`, métricas CUDA y `result_url`.
- `GET /jobs/{id}`, `GET /jobs/{id}/result`, `GET /filters`, `GET /health`.
- Métricas: `width`, `height`, `block_dim`, `grid_dim`, `total_threads`, `gpu_time_ms` (eventos CUDA + sincronización). Si falla antes del kernel quedan en `null`.
- Concurrencia: un único hilo CUDA (el contexto PyCUDA es por hilo) con cola FIFO; sobre `MAX_PENDING` responde `429`. Sin GPU responde `503`; **no hay fallback a CPU**.
- Validación por magic bytes (PNG/JPEG/WEBP), peso ≤ 10 MB, ≤ 4096×4096. Errores `400/413/422/429/503`.
- El `.bat` activa el entorno de MSVC; nvcc 12.5 necesita `-allow-unsupported-compiler` (ya en `.env.example`).
- La PC debe permitir el puerto 8090 desde Tailscale en el firewall de Windows.

### Filtros (6)
| Filtro | Clasificación | Parámetros | Kernels |
|---|---|---|---|
| `media` | convolución | `radius` 1–7 | `media` |
| `nitidez` | convolución | `amount` 0–3 | `nitidez` |
| `laplaciano` | convolución | `gain` 0.1–4 | `laplaciano` |
| `perrito` | composición | `escala` 0.6–1.6 | `blit_rgba` por cara (sprite RGBA escalado con bilineal + mezcla alfa) |
| `batalla` (Modo Batalla) | color + composición | `intensidad` 0–1 | `grade_game` (saturación, contraste, tinte, viñeta) + `blit_rgba` del HUD (vida, minimapa, munición, mira en cada cara, ¡HEADSHOT!) |
| `don_bosco` (identidad UPS) | composición | `escena` 1–2, `tono` 0–1 | `region_sum` (reducción en memoria compartida + `atomicAdd` para el tono medio de la cara) + `face_paste` (elipse con borde suavizado, ganancia de color y sepia) |

- **Caras:** OpenCV (Haar cascade, CPU) solo **localiza** las caras (cajas x, y, w, h). Todo el trabajo sobre píxeles (escalado, mezcla, color) se hace en los kernels CUDA. `perrito` y `don_bosco` responden `422 NO_FACE` si no hay ninguna cara; `batalla` sin caras pone la mira al centro.
- **Recursos:** `assets/` (sprite del perrito, HUD generado con `assets/make_sprites.py` y plantillas de Don Bosco). Pillow solo los lee y se suben **una vez** a la GPU al arrancar.
- **Métricas en filtros de varios kernels:** `block_dim` 16×16×1, `grid_dim` de la imagen de salida, `total_threads` = suma de los hilos de todos los lanzamientos, `gpu_time_ms` = eventos CUDA alrededor de toda la cadena. El detalle por lanzamiento va en `metrics.kernels`. `don_bosco` devuelve una imagen del tamaño de la plantilla (`input_width/height` = tamaño de la foto).

## 3. Backend WebFlux (servidor)
Carpeta aislada `~/upsglam-interciclo/` · contenedor `upsglam_backend` · red `upsglam_net` · puerto `100.65.10.103:18080` (solo IP Tailscale).
```bash
cd ~/upsglam-interciclo
docker compose build backend && docker compose up -d backend   # solo afecta al proyecto "upsglam"
docker logs -f upsglam_backend
```
Variables en `.env` (ver [deploy/server/.env.example](deploy/server/.env.example)): `SUPABASE_URL`, `SUPABASE_KEY`, `GPU_SERVICE_URL`, `GPU_TIMEOUT_SECONDS`, `MAX_UPLOAD_MB`.

### Endpoints (`/api`)
| Método y ruta | Auth | Descripción |
|---|---|---|
| `GET /health` | no | Estado del backend y del servicio GPU |
| `POST /auth/register` `{email,password,displayName}` | no | 201 |
| `POST /auth/login` `{email,password}` | no | `access_token`, `refresh_token` |
| `POST /auth/refresh` `{refreshToken}` | no | Nueva sesión |
| `POST /auth/logout` | JWT | Cierra sesión |
| `GET /me` | JWT | Mi perfil con `posts_count`, `followers_count`, `following_count` |
| `PUT /me` `{displayName,username,bio}` | JWT | Edita el perfil (usuario `^[a-z0-9._]{3,30}$`; 409 si está en uso) |
| `POST /me/avatar` multipart `file` | JWT | Foto de perfil (PNG/JPEG/WEBP ≤ 5 MB) en el bucket público `avatars` |
| `GET /users?q=` | JWT | Busca por usuario o nombre; sin `q` devuelve sugerencias (perfiles que aún no sigues) |
| `GET /users/{id}` | JWT | Perfil público con contadores, `is_following`, `is_me` |
| `POST/DELETE /users/{id}/follow` | JWT | Seguir / dejar de seguir (idempotente; no puedes seguirte a ti mismo) |
| `GET /users/{id}/followers`, `/following` | JWT | Listas de seguidores y seguidos |
| `GET /filters` | JWT | Catálogo con esquema de parámetros |
| `POST /jobs` multipart `file`, `filter`, `params` | JWT | Procesa en GPU, guarda original/resultado y registra el job. 201 |
| `GET /jobs`, `GET /jobs/{id}` | JWT | Historial propio con métricas (el detalle trae URL firmada de la original) |
| `GET /feed?scope&limit&before&userId` | JWT | `scope=following`: tuyas y de quienes sigues (Inicio); `scope=all`: Explorar. Feed cronológico (cursor `before` = `created_at` del último) con autor, métricas, `like_count`, `comment_count`, `liked_by_me`, `is_mine` |
| `POST /posts` `{jobId,caption}` | JWT | Publica un job propio COMPLETED. 201 · 403 si no es tuyo · 409 si ya se publicó |
| `GET/PUT/DELETE /posts/{id}` | JWT | Ver / editar pie / eliminar (solo el dueño; si no, 404) |
| `POST/DELETE /posts/{id}/like` | JWT | Like idempotente (único por usuario y post) → `like_count` |
| `GET/POST /posts/{id}/comments` `{content}` | JWT | Comentarios (1–500 caracteres) |
| `DELETE /comments/{id}` | JWT | Borra un comentario propio |
| `GET /events` (SSE) | JWT | Tiempo real: `post_created`, `post_updated`, `post_deleted`, `like`, `comment_created`, `comment_deleted`, `follow` |

Tiempo real: todas las escrituras sociales pasan por WebFlux, que las difunde con un `Sinks.Many` multicast a cada conexión SSE. Cada cliente tiene un búfer de 256 eventos (`DROP_OLDEST`), así uno lento no frena a los demás, y un comentario `ping` cada 20 s mantiene la conexión viva a través del túnel. La app reconecta con espera exponencial y recarga el feed al reconectar.

Errores: cuerpo `{"error","detail","status","metrics"}`. `metrics` solo trae valores realmente medidos; si el fallo ocurrió antes del kernel, va en `null`.

| HTTP | `error` | Cuándo |
|---|---|---|
| 400 | `INVALID_IMAGE` | El archivo no es PNG, JPEG ni WEBP por su cabecera real, o está corrupto |
| 400 | `INVALID_ID` / `BAD_REQUEST` | Id con formato inválido o cuerpo incompleto |
| 401 | — | Falta el JWT, es inválido o expiró |
| 403 | `JOB_NOT_PUBLISHABLE` | Publicar un job ajeno o que no está COMPLETED |
| 404 | `JOB_NOT_FOUND`, `POST_NOT_FOUND`, `COMMENT_NOT_FOUND`, `USER_NOT_FOUND` | No existe o no es tuyo (RLS no revela recursos ajenos) |
| 409 | `ALREADY_PUBLISHED`, `USERNAME_TAKEN` | El job ya está publicado o el usuario ya está en uso |
| 413 | `FILE_TOO_LARGE`, `IMAGE_TOO_LARGE` | Más de `MAX_UPLOAD_MB` (10 MB) o más de 4096×4096 px |
| 422 | `INVALID_FILTER`, `INVALID_PARAMS`, `NO_FACE`, `INVALID_CAPTION`, `INVALID_COMMENT`, `INVALID_USERNAME`, `INVALID_NAME`, `INVALID_BIO`, `CANNOT_FOLLOW_SELF`, `WEAK_PASSWORD` | Validación de negocio (filtro inexistente, parámetro fuera de rango, foto sin cara, textos fuera de límites, etc.) |
| 429 | `SERVER_BUSY` | Cola de la GPU llena (`MAX_PENDING`); trae `Retry-After: 2` |
| 502 | `GPU_UNREACHABLE`, `CUDA_ERROR`, `PERSISTENCE_ERROR` | Falló un servicio dependiente; el job no queda COMPLETED |
| el de Supabase | `SUPABASE_ERROR` | Se reenvía el código de Supabase Auth o REST (por ejemplo, 400 `invalid_credentials` en el login) |
| 503 | `CUDA_UNAVAILABLE` | No hay GPU o CUDA no inicializó (no se usa la CPU como respaldo) |
| 504 | `GPU_TIMEOUT` | La GPU no respondió en `GPU_TIMEOUT_SECONDS` |
Un `jobId` UUID une usuario ↔ solicitud ↔ imagen original ↔ resultado (mismo id en `X-Request-Id` hacia la GPU, fila y nombre de archivos `<user_id>/<jobId>.*`).

Limitación conocida del adelanto: como el backend escribe con el JWT del usuario, un usuario podría insertar manualmente filas de `processing_jobs` contra PostgREST. Para endurecerlo en la Fase 2 se moverán esas escrituras a la service role key (solo en el `.env` del servidor).

## 4. App Flutter
```powershell
cd flutter_app
flutter run                 # en un dispositivo/emulador
flutter build apk --debug   # APK de prueba
```
Por defecto usa `https://upsglam.unrealsunset.win` (túnel propio de Cloudflare, no requiere Tailscale en el celular); se cambia en Ajustes sin recompilar. Alternativa: `http://100.65.10.103:18080` con Tailscale.
Incluye: login/registro, perfil con foto, biografía y contadores, seguir/dejar de seguir, búsqueda de personas con sugerencias, Explorar, perfiles de otros usuarios, listas de seguidores/seguidos, crear como en Instagram (foto → tocar un filtro lo aplica al instante en la GPU, sin ajustes; mantener presionado muestra el original → Siguiente → pie de foto → Compartir; un filtro a la vez para evitar envíos duplicados), métricas GPU, historial, guardar en la galería (álbum UPSGlam), publicar, feed con paginación, likes (doble toque), comentarios, editar/eliminar publicaciones propias y actualización en tiempo real.

## 5. Pruebas e informe
Informe técnico completo: [`docs/INFORME_TECNICO.md`](docs/INFORME_TECNICO.md).

Con el compose levantado (`docker compose up -d`):

| Qué | Cómo | Salida |
|---|---|---|
| Pruebas unitarias de kernels (E1) | `docker exec upsglam_pycuda python -m pytest -v tests` | `pruebas-funcionales/resultados/E1_pytest_contenedor.txt` |
| Matriz funcional (E2, E4–E8, 2 cuentas) | `cd pruebas-funcionales; .\run_funcional.ps1` | `pruebas-funcionales/resultados/matriz_*.md`, `evidencia_*.json` |
| Micro-benchmark GPU aislado | ver cabecera de `load-tests/gpu_bench.py`; luego `load-tests\.venv\Scripts\python load-tests\plot_gpu.py` | `load-tests/results/gpu_bench.md`, gráficas 5–7 |
| Carga/estrés/recuperación (k6) | `cd load-tests; .\run.ps1` (~7 min) | `load-tests/results/resumen.md`, `k6.csv`, `k6_summary.json`, gráficas 1–4, logs |

Entorno de análisis (una vez): `python -m venv load-tests\.venv; load-tests\.venv\Scripts\pip install matplotlib numpy pillow`.
