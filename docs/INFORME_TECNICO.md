# UPSGlam — Informe técnico

**Computación Paralela · Proyecto interciclo**

Red social de fotos con filtros procesados en GPU (PyCUDA), backend reactivo (Spring WebFlux), Supabase y app Android (Flutter).

**Repositorio:** https://github.com/johnny567w/UPS_Glam

---

## 1. Resumen

**Objetivo.** Construir una red social de fotos tipo Instagram en la que el procesamiento de imágenes se haga en paralelo en la GPU con kernels CUDA propios (PyCUDA), orquestado por un backend reactivo no bloqueante (Spring WebFlux) y persistido en Supabase. El objetivo incluye medir con evidencia dónde se gasta el tiempo y cómo se comporta el sistema con varios usuarios a la vez.

UPSGlam permite tomar o elegir una foto en el teléfono, aplicarle uno de **6 filtros ejecutados con kernels CUDA propios** y publicarla en un feed con likes, comentarios, seguidores y actualización en tiempo real.

| Componente | Tecnología | Responsabilidad |
|---|---|---|
| `pycuda-service` | Python 3 · FastAPI · PyCUDA 2026.1 · CUDA 12.5 | Validar la imagen, localizar caras, ejecutar los kernels, medir con eventos CUDA |
| `webflux-backend` | Java 25 · Spring Boot 4.2.0 · WebFlux | Autenticación (JWT), orquestación GPU → Storage → BD, red social, SSE |
| Supabase | Auth · PostgreSQL (RLS) · Storage | Usuarios, modelo relacional, imágenes originales y resultados |
| `flutter_app` | Flutter 3.50 · Android | Editor tipo Instagram, feed, perfiles, búsqueda, historial con métricas GPU |

Hallazgos principales de las pruebas de rendimiento (detalle en §9):

- **El cálculo en GPU no es el cuello de botella.** Los kernels tardan entre 0.2 y 27 ms (mediana). Eso es menos del 3 % del tiempo del servicio GPU y el 0.1 % del flujo completo medido con k6.
- **En el flujo completo domina Supabase.** Con k6 la mediana es de ~2.1 s desde subir la foto hasta tener el resultado descargado:
  - ~57 % es la descarga desde Storage;
  - ~38 % son las idas y vueltas a Supabase dentro del POST;
  - la GPU es menos del 1 %.
- **Dentro del servicio GPU domina la CPU:** decodificar el JPEG, codificar el PNG y, en los filtros con cara, el detector Haar.
- **Escalado lineal sin degradación hasta 32 usuarios simultáneos:** 12.65 img/s con el P95 estable en ~2.7 s, 0 errores no controlados y **100 % de integridad** (1 040 de 1 040).
- **La política de admisión funciona:** la cola FIFO de 4 + **429** con `Retry-After` solo rechaza ráfagas (≤ 5.6 %), y las solicitudes aceptadas esperan menos de 8 ms en la cola (P95).

---

## 2. Arquitectura

```
                ┌──────────────── docker compose (red upsglam_net) ─────────────────┐
 App Android ──►│ upsglam_backend :8080  ──HTTP──►  upsglam_pycuda :8000 (sin puerto │
 (Flutter APK)  │ Spring WebFlux          nombre de  FastAPI + PyCUDA  publicado)    │
     ▲  SSE     │   │  ▲                  servicio    │                              │
     └──────────│───┘  │                              └─► GPU NVIDIA (GTX 1650)      │
                └──────┼────────────────────────────────────────────────────────────┘
                       ▼
                Supabase: Auth (JWT ES256/JWKS) · PostgreSQL + RLS · Storage (originals, results, avatars)
```

- **Entrega final (`docker-compose.yml` en la raíz).**
  - Ambos servicios viven en la red interna `upsglam_net`.
  - El backend llama a `http://pycuda-service:8000` por **nombre de servicio**, nunca `localhost`.
  - El servicio GPU no publica puertos.
  - El contenedor GPU usa la reserva `deploy.resources.reservations.devices` (driver `nvidia`).
  - El backend arranca solo cuando el `HEALTHCHECK` del servicio GPU confirma que CUDA está inicializado (`depends_on: service_healthy`).
- **Modo híbrido (usado durante el desarrollo).**
  - El backend corre en un servidor sin GPU, publicado con un túnel de Cloudflare en `https://upsglam.unrealsunset.win`.
  - El backend llega por Tailscale a esta PC, que ejecuta el servicio PyCUDA.
  - Es el mismo código; solo cambia `GPU_SERVICE_URL`.

**Trazabilidad.**
- El backend genera un UUID por solicitud y lo usa como:
  1. `X-Request-Id` hacia la GPU, que aparece en sus logs como `job=<id>`;
  2. `id` de la fila en `processing_jobs`;
  3. nombre de los archivos en Storage: `originals/<user_id>/<id>.<ext>` y `results/<user_id>/<id>.png`.
- Así un mismo identificador une **usuario ↔ solicitud ↔ original ↔ parámetros ↔ resultado ↔ log de GPU**.

---

## 3. Hardware y software

| Elemento | Versión / modelo |
|---|---|
| GPU | NVIDIA GeForce GTX 1650, 4096 MiB, compute capability 7.5 (Turing, 14 SM) |
| Driver NVIDIA | 555.97 |
| CUDA Toolkit | 12.5 (nvcc 12.5.82); imagen base `nvidia/cuda:12.5.1-devel-ubuntu24.04` |
| CPU | AMD Ryzen 7 5800HS (8 núcleos / 16 hilos) |
| RAM | 15.4 GB |
| Sistema operativo | Windows 11 Pro 10.0.26300 + WSL 2 (3.0.5) |
| Docker | Docker Desktop 29.9.3, Compose v5.7.0 (GPU vía WSL2) |
| Python / PyCUDA | Python 3.13 (local) / 3.12 (contenedor), PyCUDA 2026.1, FastAPI, NumPy, Pillow, OpenCV 4.14 (headless) |
| Java / Spring | Java 25, Spring Boot 4.2.0 (WebFlux, Reactor Netty, OAuth2 Resource Server) |
| Flutter | Flutter 3.50 (Android, APK) |
| Pruebas de carga | k6 v2.4.0 (imagen `grafana/k6`) |

---

## 4. Filtros

Todos los filtros trabajan sobre RGB `uint8` intercalado (H × W × 3); **un hilo calcula un píxel de salida**.

Reglas comunes:
- Las cuentas se hacen en `float32`.
- Se satura con `sat_u8(v) = clamp(rint(v), 0, 255)`.
- En las convoluciones el **borde es replicate**: la coordenada vecina se recorta a `[0, W-1] × [0, H-1]`.
- Pillow y OpenCV solo leen o escriben archivos y localizan caras; **ninguna operación sobre los píxeles se ejecuta en CPU**.

### 4.1 Media (suavizado) — *convolución*
- **Fórmula:**

  $\text{out}_c(x,y)=\frac{1}{(2r+1)^2}\sum_{dy=-r}^{r}\sum_{dx=-r}^{r}\text{in}_c(x+dx,\,y+dy)$
- **Máscara:** cuadrada de $(2r+1)^2$ coeficientes iguales a $1/n$. Con el valor por defecto $r=7$ es una caja de 15×15, es decir $n=225$.
- **Parámetro:** `radius` entero en [1, 7], por defecto 7. El máximo se eligió para que el efecto se note en la app.
- **Resultado esperado:** imagen desenfocada. Una imagen constante no cambia (prueba unitaria).
- **Costo:** $(2r+1)^2$ lecturas por canal y píxel. Es el filtro base más caro.

### 4.2 Nitidez (sharpening) — *convolución*
- **Máscara:**

  $\begin{bmatrix}0&-a&0\\-a&1+4a&-a\\0&-a&0\end{bmatrix}$

  Equivale a `in + a·(4·in − vecinos)`, es decir, la imagen más $a$ veces su laplaciano de 4 vecinos.
- **Parámetro:** `amount` float en [0, 3], por defecto 3.
- **Pruebas:**
  - Con $a=0$ el filtro es la identidad.
  - Un píxel de 200 con $a=1$ da 200·5 = 1000 antes del recorte, y se satura a 255.
  - Su vecino da 0 − 200 = −200, y se recorta a 0.

### 4.3 Laplaciano (bordes) — *convolución sobre luminancia*
- **Fórmula:**
  1. $Y = 0.299R + 0.587G + 0.114B$
  2. $L = \sum k\cdot Y$ con la máscara de 8 vecinos $\begin{bmatrix}-1&-1&-1\\-1&8&-1\\-1&-1&-1\end{bmatrix}$
  3. salida en gris $= \text{sat}(\text{gain}\cdot|L|)$
- **Parámetro:** `gain` float en [0.1, 4], por defecto 4.
- **Resultado esperado:** negro en zonas planas y blanco en los bordes. Prueba unitaria: una imagen plana da 0, y un punto aislado da la respuesta 8 / −1 conocida.

### 4.4 Perrito — *composición*
- **Pasos:**
  1. Copia la foto con `memcpy_dtod`.
  2. Por cada cara detectada (máximo 5), el kernel `blit_rgba` escala el sprite RGBA (orejas, nariz y lengua; 422×750) con **interpolación bilineal** y lo mezcla por alfa: $\text{out}=\text{out}(1-\alpha)+s\,\alpha$, con $\alpha=A/255$.
- **Posición:** el sprite se ancla por el centro de su nariz al punto (cx, y + 0.56·h) de la cara. La escala hace que las orejas abarquen 1.1 veces el ancho de la cara, multiplicado por el parámetro `escala`.
- **Parámetro:** `escala` en [0.6, 1.6], por defecto 1.
- **Requisito:** al menos una cara; si no hay, responde 422 `NO_FACE`.
- **Pruebas:** con un sprite opaco el resultado es una copia exacta; con α = 0 la foto no cambia; con α = 0.5 el resultado es la media de ambos.

### 4.5 Modo Batalla — *transformación de color + composición*
- **Kernel `grade_game`, parámetro de intensidad $k$:**
  1. Luminancia: $l=0.299R+0.587G+0.114B$.
  2. Saturación: $v=l+(c-l)(1+0.8k)$.
  3. Contraste: $v=(v-128)(1+0.35k)+128$.
  4. Tinte cálido: +12k en R, −10k en B.
  5. Viñeta radial: $1-0.225k(n_x^2+n_y^2)$ con coordenadas normalizadas a [−1, 1].
- **HUD encima con `blit_rgba`:** barra de vida, minimapa, munición, el logo de Free Fire abajo a la izquierda, una mira sobre cada cara y el letrero "¡HEADSHOT!". Sin caras, la mira va al centro. El logo se convierte una sola vez a RGBA con fondo transparente (`assets/make_logo.py`, clave de luminancia); la mezcla sobre la foto la hace `blit_rgba` en la GPU.
- **Parámetro:** `intensidad` en [0, 1], por defecto 0.7.
- **Pruebas:** con k = 0 el resultado es la identidad; también se verifica que la viñeta oscurece los bordes.

### 4.6 Don Bosco (identidad UPS) — *composición + reducción + color*
Tu cara se coloca en el bebé que carga Don Bosco. Hay dos escenas:
1. foto histórica (sepia);
2. campus UPS.

**Pasos:**
1. La plantilla ya está residente en la GPU y se copia a la salida con `memcpy_dtod`.
2. **`region_sum`** calcula el tono medio de la piel de la cara con una reducción en **memoria compartida**:
   - bloques de 16×16, árbol de sumas con `__syncthreads()`;
   - un `atomicAdd` por bloque al acumulador global.
3. Con ese tono se calculan ganancias por canal para igualar el tono de piel de la escena: $g=\text{clip}(1+t(\text{piel}_{\text{escena}}/\text{media}_{\text{cara}}-1),\,0.6,\,1.6)$.
4. **`face_paste`** recorre el rectángulo que envuelve la elipse de la cabeza del bebé (cx, cy, rx, ry):
   - Distancia normalizada: $d=\sqrt{u^2+v^2}$.
   - Alfa: 1 dentro de la elipse; rampa lineal en el 22 % exterior (borde suavizado); 0 fuera.
   - Toma la cara por muestreo bilineal, aplica las ganancias y, en la escena 1, mezcla a sepia con $t$.
   - Mezcla: $\text{dst}=\text{dst}(1-\alpha)+\text{cara}\cdot\alpha$.

**Parámetros:** `escena` ∈ {1, 2}; `tono` en [0, 1], por defecto 0.7.

**Pruebas:** la reducción coincide con la suma de NumPy; el centro de la elipse es opaco y lo de afuera queda intacto.

> **Nota de cumplimiento:** la *localización* de la cara (solo las cajas x, y, w, h) usa el clasificador Haar de OpenCV en CPU, sobre una copia en grises reducida a 800 px como máximo. Todas las operaciones sobre píxeles (escalado, mezcla, reducción, color) son kernels propios. Este punto se debe confirmar con el docente.

### 4.7 Tabla de clasificación

| Filtro | Clasificación | Kernels | Borde | Parámetro (rango, defecto) |
|---|---|---|---|---|
| media | convolución | `media` | replicate | radius int [1, 7], 7 |
| nitidez | convolución | `nitidez` | replicate | amount float [0, 3], 3.0 |
| laplaciano | convolución (luma) | `laplaciano` | replicate | gain float [0.1, 4], 4.0 |
| perrito | composición | `blit_rgba` × caras | recorte al lienzo | escala [0.6, 1.6], 1.0 |
| batalla | color + composición | `grade_game` + `blit_rgba` × 5–9 | recorte al lienzo | intensidad [0, 1], 0.7 |
| don_bosco | composición + reducción | `region_sum` + `face_paste` | clamp bilineal | escena {1, 2}, 1 · tono [0, 1], 0.7 |

---

## 5. Arquitectura CUDA

- **Bloque:** `16 × 16 × 1` = 256 hilos, múltiplo de 32 (8 warps). Cabe holgado en los 1024 hilos/bloque y los 64 K registros por SM de Turing.
- **Grid:** `(⌈W/16⌉, ⌈H/16⌉, 1)` sobre la **imagen de salida**. Por ejemplo, 1024×1365 da un grid de 64 × 86 = 5504 bloques y 1 409 024 hilos.
- **Coordenadas globales:**
  - `x = blockIdx.x·blockDim.x + threadIdx.x`
  - `y = blockIdx.y·blockDim.y + threadIdx.y`
- **Validación de límites:** todos los kernels empiezan con `if (x >= width || y >= height) return;`.
  - Los kernels de composición validan además contra el rectángulo destino y contra el lienzo, porque un sprite puede salirse de la foto.
- **Índice lineal:** `(y·W + x)·3 + canal`. Los accesos de hilos vecinos en x son contiguos, lo que da lecturas casi *coalesced*.
- **Tipos:**
  - Entrada y salida en `unsigned char`.
  - Acumuladores en `float`.
  - `sat_u8` redondea (`rintf`) y recorta a [0, 255].
  - Los parámetros se pasan como `np.int32` o `np.float32`, exactamente como los declara el kernel.
- **Memoria y transferencias (por solicitud):**
  1. `mem_alloc` de entrada (W·H·3) y salida.
  2. `memcpy_htod`.
  3. Lanzamiento de kernels.
  4. `memcpy_dtoh`.
  5. `free()` en un `finally`, también si hay error.
  - Los sprites y plantillas se suben **una sola vez** al iniciar y quedan residentes.
  - La memoria compartida solo se usa en `region_sum`: `__shared__ float s[3][256]`, 3 KB por bloque.
- **Medición:** `drv.Event()` registra antes del primer lanzamiento y después del último. Luego `end.synchronize()` y `start.time_till(end)` dan el `gpu_time_ms`.
  - En los filtros de composición, la medición cubre **todo el conjunto de kernels**.
  - `metrics.kernels` detalla cada lanzamiento con su grid.
  - `total_threads` es la suma de bloque × grid de **todos** los lanzamientos.
- **Errores:** las excepciones de CUDA (por ejemplo, memoria insuficiente) se convierten en `CUDA_ERROR` (500 → el backend responde 502) con las métricas que sí se alcanzaron a medir. Las que no se midieron quedan en `null`.
  - **No existe fallback a CPU.** Si CUDA no inicializa, `/health` responde `cuda_unavailable` y `/process` responde **503** `CUDA_UNAVAILABLE`.

---

## 6. Servicio de procesamiento (Python)

**Endpoints:**

| Método | Ruta | Uso |
|---|---|---|
| POST | `/process` | multipart: `file`, `filter`, `params` (JSON), cabecera `X-Request-Id` |
| GET | `/jobs/{id}` | estado y métricas de un job |
| GET | `/jobs/{id}/result` | PNG del resultado |
| GET | `/filters` | catálogo |
| GET | `/health` | estado de CUDA |

**Validaciones (en orden):**
1. `params` es JSON válido → si no, 422.
2. El filtro existe y los parámetros son conocidos, del tipo correcto y en rango → si no, 422.
3. Peso ≤ 10 MB, leyendo por bloques → si no, 413.
4. **Formato real por *magic bytes*** (PNG, JPEG o WEBP) → si no, 400.
5. Dimensiones ≤ 4096×4096 → si no, 413.
6. Cara presente cuando el filtro la requiere → si no, 422.

**Política de concurrencia.**
- **Por qué un solo hilo:** PyCUDA asocia el contexto CUDA al hilo que lo crea. Por eso **todo el trabajo CUDA ocurre en un único hilo dedicado** (`cuda-worker`), que es el dueño del contexto (`make_context` al inicio, `pop` al terminar).
- **Qué hace FastAPI:** sus hilos solo validan, decodifican y detectan caras. Ese trabajo corre con `asyncio.to_thread`, en paralelo y fuera del hilo CUDA. Después encolan la solicitud.
- **Admisión:**
  - Cola **FIFO** con capacidad `MAX_PENDING = 4` (la que se está ejecutando más las que esperan).
  - Por encima del límite responde **429 `SERVER_BUSY`** con `Retry-After: 2`.
- **Por qué así:**
  - La GPU es una sola y los kernels ya usan todos sus SM. Ejecutar solicitudes en paralelo no aumentaría el rendimiento.
  - Una cola sin límite solo convertiría la sobrecarga en latencia ilimitada y en consumo de memoria.

**Aislamiento.** Cada solicitud tiene sus propios buffers de GPU, sus propios arrays y su propia carpeta temporal (`data/jobs/<request_id>/`). Un `X-Request-Id` repetido se rechaza con 400.

**Ciclo de vida de los temporales.**
- El PNG queda en `data/jobs/<id>/result.png` hasta que el backend lo descarga.
- `cleanup_old_jobs()` borra las carpetas con más de `JOB_TTL_SECONDS` (1 h).
- En el compose, esos temporales viven en el volumen `upsglam_gpu_jobs`.

**Métricas devueltas:**
- `filter`, `width`, `height`, `block_dim`, `grid_dim`, `total_threads`, `gpu_time_ms`, `kernels[]`, `faces`.
- Agregadas para las pruebas de rendimiento:
  - `queue_wait_ms`: tiempo que la solicitud esperó en la cola FIFO.
  - `service_ms`: tiempo total dentro del servicio.

---

## 7. Backend reactivo (Spring WebFlux) y Supabase

### 7.1 Programación no bloqueante
- **Componentes:** todo el flujo es `Mono`/`Flux` sobre Reactor Netty. Los clientes HTTP (GPU y Supabase) son `WebClient`. No hay llamadas bloqueantes, así que no fue necesario usar `Schedulers.boundedElastic()`.
- **Flujo de `POST /api/jobs`:**
  1. Lee el multipart con un límite de 10 MB (`DataBufferUtils.join`); si lo excede, responde 413.
  2. Valida el filtro contra la tabla `filters`.
  3. Llama a la GPU.
  4. Sube el original y el resultado a Storage **en paralelo** (`Mono.when`).
  5. Hace el `INSERT` en `processing_jobs`.
  6. Devuelve el job con la URL pública del resultado, la URL firmada del original y `timings` por etapa: `gpu_call_ms`, `storage_ms`, `db_ms`, más los del servicio GPU.
- **Timeouts:**
  - GPU: 60 s → 504 `GPU_TIMEOUT`.
  - Supabase REST: 30 s.
  - Subidas a Storage: 60 s.
  - Si la GPU no es alcanzable: 502 `GPU_UNREACHABLE`.
  - El pool de conexiones hacia la GPU descarta las conexiones inactivas a los 3 s, porque uvicorn las cierra a los 5 s.
- **Errores:** `ApiException`, con un formato uniforme `{error, detail}` y el código HTTP correspondiente.
  - **Un fallo nunca se marca como exitoso.** Ante cualquier error de la GPU se registra una fila `FAILED` con el error y solo las métricas realmente medidas.
  - Si falla Storage o la base de datos, no se crea la fila `COMPLETED` (502 `PERSISTENCE_ERROR`).
  - Además, la tabla tiene la restricción `completed_requires_result`, que exige `result_path` cuando el estado es COMPLETED.
- **Tiempo real (SSE `GET /api/events`):**
  - Un `Sinks.many().multicast().directBestEffort()` reparte los eventos: `like`, `comment_created`, `comment_deleted`, `post_created`, `post_updated`, `post_deleted` y `follow`.
  - Cada suscriptor tiene **backpressure** `onBackpressureBuffer(256, DROP_OLDEST)`: un cliente lento pierde los eventos más viejos y no frena a los demás.
  - Se envía un *heartbeat* cada 20 s.
  - Al reconectar, la app recarga el feed.

### 7.2 Autenticación y autorización
- **Login:** la app inicia sesión a través del backend (`/api/auth/*`, que usa Supabase Auth). Después envía `Authorization: Bearer <JWT>`.
- **Validación del JWT:** el backend lo valida como *resource server*, con firma **ES256 contra el JWKS** de Supabase y verificación de expiración, en **todas las rutas** salvo `/api/auth/*` y `/api/health`.
- **Acceso a Supabase:**
  - El backend llama a PostgREST y Storage **con el JWT del propio usuario**, así que las políticas **RLS** se aplican siempre.
  - **No se usa la service role key.**
  - La única clave en el backend y en la APK es la *publishable key*, pública por diseño.

### 7.3 Modelo relacional

El diagrama entidad-relación completo, las restricciones y los permisos RLS por tabla están en [`MODELO_DATOS.md`](MODELO_DATOS.md).

![Diagrama entidad-relación de UPSGlam](img/modelo_er.png)

| Tabla | Clave y restricciones principales |
|---|---|
| `profiles` | PK = FK a `auth.users(id)`; `username` único con formato `^[a-z0-9._]{3,30}$`; `bio` ≤ 150 |
| `filters` | `name` único; descripción y esquema de parámetros (los 6 filtros) |
| `processing_jobs` | FK a `user_id` y `filter_id`; `status ∈ {PROCESSING, COMPLETED, FAILED}`; `params`, rutas, `error`, `width`, `height`, `block_dim`, `grid_dim`, `total_threads`, `gpu_time_ms`; check `completed_requires_result` |
| `posts` | FK a `user_id`; `job_id` **único** (un resultado se publica una sola vez); caption ≤ 2200 |
| `comments` | FK a `post_id` y `user_id`; contenido de 1 a 500 caracteres |
| `likes` | **`unique(post_id, user_id)`** |
| `follows` | PK `(follower_id, following_id)`; check que impide seguirse a sí mismo |

**Políticas RLS:**
- Cada usuario inserta y modifica solo filas con `user_id = auth.uid()`.
- Los jobs propios son privados; los jobs publicados son visibles para todos.
- Solo el autor puede editar o borrar sus publicaciones y comentarios.

### 7.4 Almacenamiento

| Bucket | Acceso | Ruta |
|---|---|---|
| `originals` | **privado**; el dueño lo ve mediante URL firmada de 1 h | `<user_id>/<job_id>.<ext>` |
| `results` | público (lo muestra el feed) | `<user_id>/<job_id>.png` |
| `avatars` | público | `<user_id>/<ts>.<ext>` |

Las políticas de Storage exigen que la primera carpeta de la ruta sea `auth.uid()`. Así nadie puede escribir, sobrescribir ni borrar archivos de otro usuario.

### 7.5 Aplicación móvil (Flutter)

La APK solo habla con el backend (nunca con la GPU ni con la base directamente). La URL del backend se configura en **Ajustes**, así funciona tanto con el dominio público como con la PC por la red local.

| Pantalla | Funciones |
|---|---|
| Inicio de sesión / registro | Cuenta de Supabase Auth a través del backend; el JWT se guarda y se renueva |
| Crear (editor) | Cámara o galería → tira de filtros con miniaturas → vista previa; **tocar de nuevo el filtro seleccionado abre controles deslizantes** con los parámetros de su esquema (rango y paso tomados de `filters.params_schema`) y reprocesa en la GPU; mantener pulsada la foto muestra el original; guardar en la galería, compartir o publicar con descripción |
| Feed | Publicaciones de todos los usuarios, likes, comentarios y edición o borrado de las propias; se actualiza en tiempo real por **SSE** sin recargar |
| Perfil y búsqueda | Avatar, biografía, seguidores y seguidos, buscar usuarios y seguirlos |
| Historial | Cada procesamiento con su estado y métricas de GPU: `block_dim`, `grid_dim`, hilos totales y `gpu_time_ms` |

Los errores del backend llegan con un código (`INVALID_IMAGE`, `FILE_TOO_LARGE`, `NO_FACE`, `SERVER_BUSY`…) y la app muestra un mensaje en español en lugar de fallar.

---

## 8. Validación funcional

Hay un script automatizado, [`pruebas-funcionales/funcional.py`](../pruebas-funcionales/funcional.py), que se ejecuta con `run_funcional.ps1` y usa dos cuentas. Cubre los escenarios 2, 4, 5, 6, 7 y 8 contra el backend real y guarda cada petición y respuesta, los eventos SSE y las líneas de log de la GPU en `pruebas-funcionales/resultados/`.

| # | Escenario | Cómo se prueba | Evidencia |
|---|---|---|---|
| E1 | Filtros y efecto UPS | 16 pruebas unitarias con matrices pequeñas de resultado conocido (media constante y centro conocido, nitidez identidad y saturación, laplaciano plano y punto, blit exacto y mezcla α, region_sum contra NumPy, face_paste centro y exterior, grade_game identidad y viñeta, métricas de grid, parámetros fuera de rango) + imágenes representativas | `resultados/E1_pytest_contenedor.txt` — **16/16 OK** dentro del contenedor GPU |
| E2 | Uso real de GPU | Se procesa una imagen y se busca su `id` en los logs de `upsglam_pycuda` (`job=<id> … COMPLETED metrics={… gpu_time_ms, kernels}`) | matriz + `evidencia_*.json` |
| E3 | Flujo completo desde la APK | login → elegir foto → filtro → ajustar → ver → guardar en galería → compartir → aparece en el feed | se demuestra en vivo con la APK durante la defensa |
| E4 | Aislamiento multiusuario | Dos usuarios envían a la vez imágenes de tamaños distintos (3 rondas). Se descarga cada PNG y se comprueba que su tamaño y su carpeta `<user_id>` sean los del emisor. Además, B intenta leer el job de A y debe recibir 404 | matriz |
| E5 | Entradas inválidas | `.txt` renombrado a `.png` → 400; 11 MB → 413; filtro inexistente → 422; `radius=99` → 422; sin JWT → 401 | matriz |
| E6 | Permisos y tiempo real | B intenta editar o borrar el post de A (403/404, el post queda intacto); B da like y comenta y A recibe los eventos SSE (se mide la latencia); solo el autor borra su comentario; el dueño edita y borra con su evento | matriz + eventos SSE |
| E7 | Historial, métricas y modelo | La fila de `processing_jobs` (`GET /api/jobs/{id}`) y el log del servicio GPU tienen `block_dim`, `grid_dim`, `total_threads` y `gpu_time_ms` idénticos | matriz |
| E8 | Recuperación ante fallos | Archivo corrupto → la siguiente solicitud válida se completa. `perrito` sin cara → fila `FAILED` con métricas `null` y la siguiente solicitud se completa. Ningún job con error queda como COMPLETED | matriz |

<!-- RESULTADOS_FUNCIONALES -->
#### Resultados de la ejecución (6-dic-2026, 17:49 UTC)

**Resultado global: 16/16 casos OK.** Se usaron dos cuentas reales de la app (A y B) contra el stack de `docker compose`. Además, E1 da 16/16 en pytest dentro del contenedor GPU.

Evidencia completa (cada petición con su respuesta, los eventos SSE recibidos por A y las líneas de log de la GPU):
- `pruebas-funcionales/resultados/evidencia_20261206_124949.json`
- `matriz_20261206_124949.md`

| # | Caso | Entrada | Pasos | Esperado | Obtenido | Resultado |
|---|---|---|---|---|---|---|
| E2 | Uso real de GPU trazado por request_id | vu_03.jpg (243×183), filtro media | POST /api/jobs → buscar job.id en los logs de upsglam_pycuda | El log del servicio PyCUDA muestra el mismo id con métricas de eventos CUDA | 2 líneas con job=f33170a2…; gpu_time_ms=2.776, kernels=[None] | ✅ |
| E7 | Métricas persistidas = métricas del servicio GPU | job f33170a2-4739-4353-a02f-c95f66b396d9 | GET /api/jobs/{id} (fila de processing_jobs) vs log del servicio GPU | width, height, block_dim, grid_dim, total_threads y gpu_time_ms idénticos | BD: {"width": 243, "height": 183, "block_dim": [16, 16, 1], "grid_dim": [16, 12, 1], "total_threads": 49152, "gpu_time_ms": 2.776} \| GPU: {"width": 243, "height": 183, "block_dim": [16, 16, 1], "grid_dim": [16, 12, 1], "total_threads": 49152, "gpu_time_ms": 2.776} | ✅ |
| E4 | Aislamiento multiusuario (ronda 1) | A: vu_10.jpg 250×190 laplaciano \| B: vu_30.jpg 270×210 nitidez, enviados a la vez | 2 hilos POST /api/jobs simultáneos → descargar cada PNG → comparar tamaño y dueño; B pide el job de A | Cada uno recibe SU resultado (tamaño y carpeta de su user_id); B no puede leer el job de A (404) | A 201 PNG (250, 190) · B 201 PNG (270, 210) · B→job de A: 404 | ✅ |
| E4 | Aislamiento multiusuario (ronda 2) | A: vu_11.jpg 251×191 laplaciano \| B: vu_31.jpg 271×211 nitidez, enviados a la vez | 2 hilos POST /api/jobs simultáneos → descargar cada PNG → comparar tamaño y dueño; B pide el job de A | Cada uno recibe SU resultado (tamaño y carpeta de su user_id); B no puede leer el job de A (404) | A 201 PNG (251, 191) · B 201 PNG (271, 211) · B→job de A: 404 | ✅ |
| E4 | Aislamiento multiusuario (ronda 3) | A: vu_12.jpg 252×192 laplaciano \| B: vu_32.jpg 272×212 nitidez, enviados a la vez | 2 hilos POST /api/jobs simultáneos → descargar cada PNG → comparar tamaño y dueño; B pide el job de A | Cada uno recibe SU resultado (tamaño y carpeta de su user_id); B no puede leer el job de A (404) | A 201 PNG (252, 192) · B 201 PNG (272, 212) · B→job de A: 404 | ✅ |
| E5 | Archivo falso (.txt renombrado a .png) | falso.png con contenido de texto | POST /api/jobs | 400 INVALID_IMAGE (se valida la cabecera real, no la extensión) | 400 INVALID_IMAGE | ✅ |
| E5 | Archivo que excede el límite de peso | PNG de 11 MB (límite 10 MB) | POST /api/jobs | 413 FILE_TOO_LARGE | 413 FILE_TOO_LARGE | ✅ |
| E5 | Filtro inexistente | filter=filtro_que_no_existe | POST /api/jobs | 422 INVALID_FILTER | 422 INVALID_FILTER | ✅ |
| E5 | Parámetro fuera de rango | media con radius=99 (rango 1–7) | POST /api/jobs | 422 INVALID_PARAMS | 422 INVALID_PARAMS: 'radius'=99 fuera de rango [1, 7] | ✅ |
| E5 | Ruta protegida sin JWT | GET /api/jobs sin Authorization | GET /api/jobs | 401 | 401 | ✅ |
| E8 | Error controlado y luego solicitud válida | 1) archivo corrupto 2) vu_05.jpg válida | POST inválido → POST válido → GET /api/jobs | El fallo NO se guarda como COMPLETED; la siguiente válida se procesa normal | fallo: 400 INVALID_IMAGE · válida: 201 COMPLETED · jobs COMPLETED con error: 0 | ✅ |
| E8 | Fallo dentro del servicio GPU y recuperación | perrito sobre imagen SIN cara, luego nitidez válida | POST → GET /api/jobs → POST | 422 NO_FACE, fila FAILED con métricas en null; la siguiente se completa | 422 NO_FACE · fila FAILED: True (gpu_time_ms=None) · siguiente: 201 COMPLETED | ✅ |
| E6 | Permisos: B no puede editar ni borrar la publicación de A | post de A | B: PUT y DELETE /api/posts/{id} → A: GET | 403/404 para B y la publicación intacta | PUT 404 POST_NOT_FOUND · DELETE 404 POST_NOT_FOUND · caption intacto: True | ✅ |
| E6 | Tiempo real: A ve el like y el comentario de B sin recargar | A conectado a GET /api/events (SSE); B da like y comenta | B: POST like / POST comentario → A recibe eventos | A recibe 'like' y 'comment_created' por SSE | like 200 → evento en 2411 ms (1 likes) · comentario 201 → evento en 2411 ms | ✅ |
| E6 | Borrado de comentarios | comentario de B en post de A | A intenta borrar → B borra el suyo | Solo el autor del comentario puede borrarlo | A: 404 · B: 204 | ✅ |
| E6 | El dueño sí puede editar y borrar | post de A | A: PUT y DELETE /api/posts/{id} | 200/204 y eventos post_updated / post_deleted | PUT 200 · DELETE 204 · eventos: True/True | ✅ |

**Notas de la ejecución:**
- **Tiempo real (E6):** el evento SSE de A se recibió en el mismo instante en que B recibió su respuesta (like a las 17:49:38.087 UTC, comentario a las 17:49:40.498 UTC). Esto es así porque el backend publica el evento apenas se confirma la escritura en la base.
- **Por qué la matriz muestra "2411 ms":** ese valor es la petición HTTP completa, no la entrega del evento. En esta corrida las peticiones del script (Python en Windows a `localhost`) llevaban unos ~2 s extra, porque Python intentaba primero IPv6 (`::1`); medido después: 2 065 ms contra 5 ms con `127.0.0.1`. El script ya usa `127.0.0.1` y mide la latencia del evento desde la respuesta. k6 no se vio afectado, porque llama al backend por la red interna de Docker.
- **E6, permisos:** cuando B intenta editar o borrar la publicación de A, recibe **404 `POST_NOT_FOUND`** en vez de 403. Es intencional: con RLS, la actualización o el borrado no encuentran filas del usuario B, así que no se revela si la publicación existe.
- **E2:** la matriz muestra `kernels=[None]` por un error de mi script: leía la clave `name` en vez de `kernel`. La línea de log guardada en la evidencia muestra `"kernels": [{"kernel": "media", …}]`. El script ya está corregido.
- **E3 (flujo desde la APK):** se demuestra en vivo con la APK durante la defensa; usa los mismos endpoints que cubren E2 y E4–E8.

---

## 9. Pruebas de rendimiento

### 9.1 Micro-benchmark del servicio GPU (aislado)

- **Qué se midió:** el script [`load-tests/gpu_bench.py`](../load-tests/gpu_bench.py) llama directamente al servicio PyCUDA desde dentro de su contenedor, sin backend ni Supabase.
- **Datos:** una foto real con cara, reescalada a 256, 512, 1024 y 2048 px de ancho.
- **Repeticiones:** 15 por cada filtro y resolución, más 2 de calentamiento que se descartan.
- **Tablas completas:** `load-tests/results/gpu_bench.md`.

| Filtro | 1024×1365: kernel (mediana) | 1024×1365: servicio completo | 2048×2731: kernel | 2048×2731: servicio |
|---|---:|---:|---:|---:|
| media (15×15) | 6.98 ms | 330 ms | 27.36 ms | 1158 ms |
| nitidez | 0.41 ms | 368 ms | 1.09 ms | 1314 ms |
| laplaciano | 0.60 ms | 371 ms | 1.38 ms | 1263 ms |
| perrito | 0.30 ms | 380 ms | 0.65 ms | 1023 ms |
| batalla | 0.51 ms | 437 ms | 0.93 ms | 1228 ms |
| don_bosco | 0.68 ms | 462 ms | 1.12 ms | 513 ms |

![Kernel vs resolución](../load-tests/results/graficas/5_gpu_kernel_vs_resolucion.png)
![GPU vs CPU en el servicio](../load-tests/results/graficas/6_servicio_gpu_vs_cpu.png)

**Lectura:**
- **Escalado:** el tiempo de kernel crece con el número de píxeles, como se espera de un kernel de un hilo por píxel. `media` es el único con costo apreciable, porque hace 225 lecturas por canal; los demás no llegan a 1.5 ms ni a 2048 px.
- **Dónde se va el tiempo del servicio:** la GPU representa entre el **0.1 y el 2.5 %**. El resto es CPU: decodificar el JPEG, convertir a array, copiar Host↔Device, codificar el PNG (lo que más pesa) y, en los filtros con cara, el detector Haar.
- **Caso `don_bosco`:** su salida siempre tiene el tamaño de la plantilla (1088×1440), así que su costo casi no depende de la foto de entrada.

**Concurrencia contra la GPU** (filtro media, 1024 px, MAX_PENDING = 4, 3 ráfagas simultáneas por nivel):

| Clientes simultáneos | Aceptadas | Rechazo 429 | Latencia mediana (aceptadas) | Espera en cola máx. |
|---:|---:|---:|---:|---:|
| 1 | 3/3 | 0 % | 337 ms | 3.9 ms |
| 2 | 6/6 | 0 % | 373 ms | 13.9 ms |
| 4 | 12/12 | 0 % | 438 ms | 34.4 ms |
| 8 | 13/24 | 46 % | 477 ms | 38.9 ms |
| 16 | 21/48 | 56 % | 583 ms | 62.6 ms |

![Concurrencia](../load-tests/results/graficas/7_concurrencia_gpu.png)

**Lectura:**
- Con hasta 4 clientes simultáneos se aceptan todas las solicitudes.
- Por encima de 4, el sobrante recibe 429 de inmediato, y la latencia de las aceptadas sube poco: de 337 a 583 ms con 16 clientes.
- La espera en la cola de la GPU nunca supera los 63 ms, porque cada kernel dura milisegundos.
- La mayor parte de la latencia es la decodificación y codificación en CPU. Esas etapas sí corren en paralelo, en el pool de hilos de FastAPI.

### 9.2 Prueba de carga del flujo completo (k6)

- **Script:** [`load-tests/upsglam.js`](../load-tests/upsglam.js), ejecutado con `load-tests/run.ps1` contra el `docker compose`. k6 corre en la misma red Docker y llama a `http://backend:8080`.
- **Qué se mide:** desde `POST /api/jobs` hasta que **el PNG resultado está descargado** desde Supabase Storage, porque el procesamiento es síncrono y no necesita *polling*.
- **Métricas que se separan:**
  - **HTTP:** `post_ms` y `download_ms`.
  - **Procesamiento completo:** `e2e_ms`.
  - **Etapas:** `queue_wait_ms`, `gpu_kernel_ms`, `gpu_service_ms`, `gpu_call_ms`, `storage_ms` y `db_ms`, que vienen en `timings` de la respuesta.
- **Escenario representativo fijo:**
  - **Filtro:** `media` con `radius = 7` (máscara 15×15). Es el filtro base más costoso, así que acota por arriba a los otros dos.
  - **Imágenes:** JPEG sintéticas de ~250 px (240–287 × 180–227), con degradado, ruido y bordes. **El tamaño de cada imagen es único por VU**, lo que permite verificar la integridad.
  - **Por qué imágenes pequeñas:**
    1. Cada solicitud completada sube 2 archivos a Supabase, y el plan gratuito tiene una cuota de Storage limitada. Con fotos de 2 MP, una corrida dejaría varios GB.
    2. El micro-benchmark (§9.1) ya caracteriza cómo crece el costo con la resolución.
  - **Tiempo de pensar:** 0.5 s entre fotos; ante un 429, el cliente espera 1 s (*backoff*).
- **Etapas:**

| Etapa | VUs | Duración | Propósito |
|---|---:|---|---|
| calentamiento | 1 | 20 s | JIT de la JVM, conexiones y caché; **se reporta aparte** |
| carga_baja | 2 | 45 s | nivel 1 |
| carga_media | 4 | 45 s | nivel 2 (escenario principal) |
| carga_alta | 8 | 45 s | nivel 3 |
| repeticion_media | 4 | 45 s | repite el escenario principal para medir la consistencia |
| estres_12 → estres_32 | 12, 16, 24, 32 | 20 s c/u | incremento progresivo |
| recuperacion | 2 | 45 s | vuelta a la estabilidad e integridad |

Entre etapas hay 5 s de pausa para que se vacíe la cola.

- **Criterio de parada (definido antes de ejecutar):** si en cualquier escalón de estrés más del 20 % de las solicitudes falla por un motivo **distinto de 429**, k6 aborta la prueba (`abortOnFail`). El 429 es el rechazo controlado de la política de admisión, no un fallo.
- **Punto de degradación:** el primer nivel donde el P95 de `e2e` supera 3 veces el P95 de la carga baja, o donde el rechazo supera el 50 %.
- **Integridad:** se lee la cabecera IHDR del PNG descargado y se exige que coincida con el ancho y alto de la imagen que envió **ese** VU. También se verifica que el JSON y el estado sean `COMPLETED`.
- **Contraste con un resultado previamente validado** (agregado después de la corrida del 6-dic):
  1. En `setup()`, antes de la carga y sin concurrencia, cada una de las 48 imágenes se procesa una vez y se guarda el SHA-256 de su PNG como referencia.
  2. Bajo carga, cada resultado debe ser **idéntico bit a bit** a su referencia.
  - **Por qué funciona:** los kernels son deterministas. Se verificó procesando la misma imagen 3 veces en serie y 4 en concurrencia con media, nitidez y laplaciano, y se obtuvo el mismo hash en todos los casos.
- **Condiciones de ejecución:**
  - **Generador de carga:** k6 v2.4.0 en un contenedor (`grafana/k6`) **en la misma PC** que el backend y la GPU, conectado a la red Docker `upsglam_net`, así que no pasa por la red física.
  - **Ruta a Supabase:** el tráfico hacia Supabase (región en la nube) sale por la conexión doméstica de Internet de la PC.
  - **Mientras corría la prueba:** la PC no se usó para otra cosa y estuvo enchufada a la corriente.
  - **Duración:** cada nivel dura lo indicado en la tabla, con pausas de 5 s; en total, 6 min 12 s.
- **Correlación por `request_id`:** cada muestra de k6 lleva el tag `job=<id>`, el mismo que aparece en `log_pycuda.txt` y `log_backend.txt`, que se capturan durante la prueba.

<!-- RESULTADOS_K6 -->
#### Resultados (corrida del 6-dic-2026, 17:09–17:15 UTC, equipo dedicado)

**Totales:**
- 1 061 solicitudes: **1 040 completadas** y 21 rechazadas con 429.
- **0 errores** distintos de 429.
- **Integridad 100 %:** 1 040 de 1 040 PNG descargados corresponden en ancho y alto a la imagen que envió ese VU.

Datos crudos:
- Muestras: `load-tests/results/k6.csv` (5 MB).
- Resumen de k6: `k6_summary.json`.
- Consola: `k6_consola.txt`.
- Logs de ambos servicios: `log_pycuda.txt` y `log_backend.txt`.

| Nivel | VUs | Solicitudes | Completadas | Throughput (img/s) | e2e mediana (ms) | e2e P95 (ms) | POST P95 (ms) | Rechazo 429 | Otros errores |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| calentamiento *(aparte)* | 1 | 8 | 8 | 0.40 | 2 282 | 2 676 | 1 389 | 0 % | 0 % |
| carga_baja | 2 | 35 | 35 | 0.78 | 2 045 | 2 807 | 1 187 | 0 % | 0 % |
| carga_media | 4 | 70 | 70 | 1.56 | 2 099 | 2 628 | 1 283 | 0 % | 0 % |
| carga_alta | 8 | 141 | 141 | 3.13 | 2 133 | 2 765 | 1 252 | 0 % | 0 % |
| repeticion_media | 4 | 72 | 72 | 1.60 | 2 125 | 2 757 | 1 137 | 0 % | 0 % |
| estres_12 | 12 | 97 | 96 | 4.80 | 2 141 | 2 681 | 1 295 | 1.0 % | 0 % |
| estres_16 | 16 | 133 | 128 | 6.40 | 2 107 | 2 714 | 1 427 | 3.8 % | 0 % |
| estres_24 | 24 | 201 | 201 | 10.05 | 1 997 | 2 760 | 1 239 | 0 % | 0 % |
| estres_32 | 32 | 268 | 253 | 12.65 | 2 090 | 2 649 | 1 216 | 5.6 % | 0 % |
| recuperacion | 2 | 36 | 36 | 0.80 | 2 060 | 2 602 | 1 192 | 0 % | 0 % |

**Desglose por etapa** (mediana en ms; es casi idéntico en todos los niveles):

| Etapa | carga_media | estres_32 | % del e2e |
|---|---:|---:|---:|
| Espera en la cola FIFO de la GPU | 0.07 | 0.07 | 0.0 % |
| Kernels CUDA (eventos) | 2.91 | 3.05 | 0.1 % |
| Servicio GPU completo (decodificar + kernel + PNG) | 13.0 | 14.8 | 0.7 % |
| Llamada backend → GPU (incluye la red interna) | 18.1 | 18.6 | 0.9 % |
| Subida a Supabase Storage (2 archivos en paralelo) | 274.6 | 270.5 | 13 % |
| INSERT en `processing_jobs` | 176.0 | 167.8 | 8 % |
| Otras consultas a Supabase dentro del POST (validar filtro + URL firmada) | ~367 | ~353 | 17 % |
| Descarga del PNG desde Storage (cliente) | 1 198 | 1 206 | 57 % |

En el P95 de estres_32, la espera en cola sube a 7.5 ms y el servicio GPU a 31 ms. Sigue siendo una fracción mínima del total.

![Latencia e2e](../load-tests/results/graficas/1_latencia_e2e.png)
![Throughput y rechazo](../load-tests/results/graficas/2_throughput_rechazo.png)
![Desglose por etapa](../load-tests/results/graficas/3_desglose_etapas.png)
![Línea de tiempo](../load-tests/results/graficas/4_linea_tiempo.png)

**Correlación por `request_id`:**
- Los 1 040 `job.id` completados en k6 aparecen en `log_pycuda.txt` como `job=<id> … COMPLETED metrics={…}`.
- El `gpu_time_ms` de cada uno coincide exactamente (diferencia máxima 0.0 ms).
- Los 21 rechazos 429 de k6 coinciden con las 21 respuestas 429 del servicio GPU.
- Ejemplo: `e4dd95e0-a353-4f06-afdf-52edb5c14a0c`, imagen 257×197, grid [17, 13, 1], 56 576 hilos, kernel 3.08 ms, cola 0.07 ms, servicio 13.7 ms.

**Consistencia:** la mediana e2e de la repetición difiere solo **+1.2 %** de la carga media original (2 125 vs 2 099 ms).

**Criterio de parada:**
- **No se alcanzó la degradación** definida (P95 > 8 422 ms, o rechazo > 50 %).
- Tampoco se activó el aborto por errores (> 20 % de errores distintos de 429).
- El límite documentado es el máximo del plan: **32 VUs simultáneos**, con 12.65 img/s y el P95 estable en ~2.7 s.

---

## 10. Respuestas a las preguntas de análisis

<!-- RESPUESTAS -->
Preguntas tomadas textualmente de la rúbrica ("Evidencias y análisis"). Todas las cifras salen de la corrida de §9.2, y cada afirmación se clasifica así:
- **[Verificado]** se comprobó con métricas o registros: `k6.csv`, `k6_summary.json`, `log_pycuda.txt`, `log_backend.txt`, `gpu_bench.csv`.
- **[Hipótesis]** es una explicación coherente con los datos, pero que no se aisló experimentalmente.

**1. ¿Cómo cambian los tiempos de respuesta, el percentil 95, los procesamientos exitosos por segundo y los errores al aumentar la carga?**

| VUs | 2 | 4 | 8 | 12 | 16 | 24 | 32 |
|---|---:|---:|---:|---:|---:|---:|---:|
| e2e mediana (ms) | 2 045 | 2 099 | 2 133 | 2 141 | 2 107 | 1 997 | 2 090 |
| e2e P95 (ms) | 2 807 | 2 628 | 2 765 | 2 681 | 2 714 | 2 760 | 2 649 |
| Exitosos/s | 0.78 | 1.56 | 3.13 | 4.80 | 6.40 | 10.05 | 12.65 |
| Rechazo 429 | 0 % | 0 % | 0 % | 1.0 % | 3.8 % | 0 % | 5.6 % |
| Otros errores | 0 % | 0 % | 0 % | 0 % | 0 % | 0 % | 0 % |

- **[Verificado]** Los tiempos de respuesta **no cambian** con la carga. La mediana se mantiene entre 2.0 y 2.15 s y el P95 entre 2.6 y 2.8 s, de 2 a 32 usuarios.
- **[Verificado]** Los procesamientos exitosos por segundo crecen **linealmente** con los usuarios: ×16 usuarios dan ×16 throughput.
- **[Verificado]** Lo mismo se ve en los tiempos HTTP (`post_ms` P95 de 1.1–1.4 s) y en el procesamiento completo.
- **[Verificado]** No hubo ningún error distinto de 429. Los 429 aparecen solo desde 12 usuarios y no superan el 5.6 %.
- **[Verificado]** Los valores son coherentes con la ley de Little para un sistema no saturado: X = N/(R+Z) = 32/(2.09 s + 0.5 s) ≈ 12.4/s, contra 12.65/s medido.

**2. ¿Qué límite o degradación se observó y qué componente podría explicarlo?**

- **Degradación (verificado).** No se observó degradación significativa con el criterio definido antes de ejecutar (P95 > 8 422 ms o rechazo > 50 %). El límite documentado es el máximo del plan: 32 usuarios simultáneos.
- **Único efecto de la carga: los 429 (verificado).** Entran solo los primeros 4 que llegan juntos; el resto se rechaza.
  - El servicio GPU registró exactamente los mismos 21 rechazos que vio k6.
  - Las solicitudes aceptadas esperaron como máximo 7.5 ms (P95) en la cola, frente a 0.07 ms en carga baja.
  - El rechazo no crece de forma monótona (16 usuarios: 3.8 %; 24 usuarios: 0 %). Depende de **ráfagas** de llegadas casi simultáneas, no de la carga media.
- **Componente que explica la latencia (verificado por etapa).** Supabase:
  - la descarga desde Storage es el 57 % del total;
  - subida + INSERT son el ~21 % (las otras consultas del POST se tratan en el punto siguiente);
  - la GPU es menos del 1 % (servicio 13 ms, kernel 3 ms).
- **Otras consultas del POST (derivado por diferencia, sin instrumentar).** Los ~360 ms del POST que no cubren las etapas medidas corresponden a las otras dos consultas a Supabase: validar el filtro y firmar la URL del original.
- **[Hipótesis] Por qué la descarga tarda ~1.2 s** para PNG de ~100–200 KB: la distancia de red a la región de Supabase y que cada objeto es nuevo, así que no está en la caché de la CDN. No se midió el RTT ni la región.
- **[Hipótesis] Cuál sería el primer límite real** si se subiera más la carga:
  - con estas imágenes pequeñas, Supabase (límites de tasa del plan gratuito) o la CPU de esta misma PC, que también ejecuta k6;
  - con fotos de 2048 px, la codificación PNG en CPU del servicio GPU: ~1.2 s por imagen según §9.1, contra 27 ms de kernel.

  Ninguno de los dos se alcanzó en esta prueba.

**3. ¿Cómo se relaciona el tiempo GPU de cada solicitud con el tiempo completo y el comportamiento de las colas?**
- **[Verificado]** Los 1 040 `request_id` completados se cruzaron uno por uno con el log del servicio GPU, y el `gpu_time_ms` (eventos CUDA) coincide exactamente (diferencia máxima de 0.0 ms).
- **[Verificado]** Proporciones del tiempo completo (~2.1 s):
  - kernel: 2.8–3.1 ms (≈ 0.14 %);
  - servicio GPU completo: 13–15 ms (≈ 0.7 %);
  - llamada backend → GPU: 18 ms (≈ 0.9 %).
- **[Verificado]** El tiempo de kernel es **constante con la carga** (mediana 2.7–3.1 ms en todos los niveles): la GPU no se satura.
- **[Verificado]** La espera en la cola FIFO solo aparece en estrés y sigue siendo mínima. Su P95 pasa de 0.1–0.9 ms (carga) a 3–7.5 ms (estrés), porque cada solicitud ocupa el hilo CUDA solo unos milisegundos.
- **[Verificado]** El P95 del servicio GPU sube de 14 a 31 ms en estrés. La cola explica solo ~7 ms; el resto es decodificación y codificación en CPU compitiendo por los núcleos.
- **[Verificado]** El micro-benchmark aislado (§9.1) muestra la misma relación a otras resoluciones: la GPU es entre el 0.1 y el 2.5 % del tiempo del servicio. Con 16 clientes simultáneos, la espera en cola nunca superó los 63 ms.
- **Conclusión:** en este sistema el tiempo GPU es **despreciable** frente al tiempo completo, y las colas no son el cuello de botella.

**4. ¿El servicio se recupera al reducir la carga y mantiene la correspondencia correcta entre usuarios, solicitudes y resultados?**
- **[Verificado] Recuperación.** Tras 32 usuarios, la etapa de recuperación (2 usuarios) vuelve a los valores de la carga baja:

  | | Mediana | P95 | Rechazo | Errores |
  |---|---:|---:|---:|---:|
  | Recuperación | 2 060 ms | 2 602 ms | 0 % | 0 |
  | Carga baja (antes) | 2 045 ms | 2 807 ms | 0 % | 0 |

  - La cola de la GPU vuelve a 0.07 ms (mediana).
  - La gráfica de línea de tiempo no muestra arrastre.
- **[Verificado] Correspondencia solicitud ↔ resultado.** Fue del 100 % en todas las etapas:
  - cada VU envía una imagen de tamaño único;
  - los 1 040 PNG descargados tienen exactamente el tamaño de la imagen enviada por ese VU (cabecera IHDR);
  - el `job.id` de cada uno corresponde a su línea en el log de la GPU.
- **[Verificado] Correspondencia entre usuarios distintos.** Como todos los VUs de k6 comparten una cuenta, esto se verificó en la matriz funcional (E4) con dos cuentas reales enviando a la vez en 3 rondas:
  - cada uno recibió su propio resultado, en la carpeta de su `user_id`;
  - B obtuvo 404 al pedir el job de A.

**5. ¿Qué mejora concreta propondría el equipo y qué limitaciones del entorno condicionan las conclusiones?**

**Mejoras concretas**, ordenadas por impacto medido:
1. **Quitar dos idas y vueltas a Supabase del POST:**
   - guardar en memoria el catálogo de filtros (cambia muy rara vez);
   - generar la URL firmada del original solo cuando se pide el detalle.

   Ahorro esperado: ~360 ms de ~830 ms de POST (≈ −40 %).
2. **Entregar el resultado como JPEG o WEBP de calidad alta en vez de PNG.** Reduce el peso de la descarga (57 % del tiempo) y la codificación en CPU del servicio GPU, que domina con fotos grandes.
3. **Subir `MAX_PENDING` de 4 a 8–16** para imágenes ≤ 2 MP. Eliminaría los 429 por ráfagas sin aumentar la espera, que ya es de milisegundos. Mantener 4 solo para imágenes grandes, por la VRAM de 4 GB.

**Limitaciones del entorno:**
- **Todo corre en una sola PC** (Ryzen 7 5800HS + GTX 1650 de portátil): k6, backend y servicio GPU compiten por la misma CPU. En un despliegue real, el generador de carga estaría en otra máquina.
- **Supabase en plan gratuito y remoto.** Sus latencias dependen de Internet y de la hora; la corrida es una sola, del 6-dic-2026 a las 17:09 UTC. Por la cuota de Storage se usaron imágenes de ~250 px. La escala con la resolución se caracterizó aparte (§9.1), sin Supabase.
- **Usuarios y escenario:** máximo 32 usuarios virtuales con una sola cuenta y un solo filtro (`media`, el más costoso de los básicos). Los filtros con cara añaden la detección en CPU (§9.1).
- **Docker Desktop sobre WSL2 en Windows** agrega una capa de virtualización. En la defensa la GPU es compartida con la pantalla.
- **Instrumentación incompleta:** las etapas "validar filtro" y "URL firmada" se obtuvieron por diferencia, sin medirse por separado. La causa de la lentitud de la descarga es una hipótesis.

**Reproducibilidad.** Basta con `docker compose up -d` y luego `load-tests\run.ps1`, que pide la cuenta. El script, las imágenes de prueba (`load-tests/img`), los CSV y JSON exportados, los logs y las gráficas quedan en `load-tests/results/`. El micro-benchmark se reproduce con `gpu_bench.py` y `plot_gpu.py`.

---

## 11. Limitaciones y trabajo futuro

1. **La CPU domina el tiempo del servicio GPU** (codificar el PNG y decodificar el JPEG). Mejoras posibles:
   - Codificar el resultado como JPEG o WEBP.
   - Usar nvJPEG para decodificar en la GPU.
   - Encadenar (*pipeline*) la decodificación de la siguiente solicitud con el kernel de la actual.
2. **Detección de caras en CPU** (Haar). Solo produce las cajas, pero conviene acordarlo con el docente. Una alternativa es un detector en GPU, por ejemplo OpenCV DNN con backend CUDA.
3. **Supabase remoto:** la subida a Storage y el INSERT dependen de la latencia de Internet. La subida del original y la del resultado ya se hacen en paralelo.
4. **`processing_jobs` es insertable por el propio usuario (RLS).** Para que nadie pueda fabricar métricas, la inserción debería hacerla solo el backend con una clave de servicio guardada en el servidor.
5. **Archivos huérfanos:** si falla el INSERT después de la subida, los archivos quedan en Storage. Hace falta una limpieza periódica.
6. **Una sola GPU y un solo contexto:** para escalar más allá de una GPU habría que usar varias réplicas del servicio, cada una con su GPU, detrás de un balanceador.

---

## 12. Conclusiones

1. **La paralelización en GPU cumple su objetivo:** los kernels (un hilo por píxel) procesan una imagen en 0.2–27 ms según el filtro y el tamaño, una fracción mínima del tiempo total. Las métricas de cada ejecución (bloques, grid, hilos y tiempo medido con eventos CUDA) quedan guardadas y trazadas por `request_id`.
2. **En un sistema completo la GPU deja de ser el cuello de botella:** dominan la red y Supabase (descarga ~57 %, consultas ~38 %), y dentro del servicio la CPU (codificar y decodificar imágenes). Optimizar el kernel ya no mejora lo que percibe el usuario; sí lo haría reducir las idas y vueltas a Supabase y el peso del resultado.
3. **El backend reactivo escala sin degradarse:** de 2 a 32 usuarios simultáneos el rendimiento crece de forma lineal (0.78 → 12.65 img/s) con la latencia estable (P95 ~2.7 s), y concuerda con la ley de Little.
4. **La política de admisión protege la GPU:** un solo hilo CUDA con cola FIFO limitada y **429 + `Retry-After`** evita saturar la VRAM; solo rechaza ráfagas y las solicitudes aceptadas casi no esperan.
5. **El sistema es correcto bajo concurrencia:** 100 % de integridad (cada usuario recibe su propio resultado), 16/16 casos funcionales y 16/16 pruebas unitarias de los kernels; los permisos se aplican en la base con RLS, no solo en el backend.

---

## 13. Contribuciones de cada integrante

| Integrante | Contribución principal |
|---|---|
| _(nombre)_ | _(completar)_ |
| _(nombre)_ | _(completar)_ |
| _(nombre)_ | _(completar)_ |

---

## 14. Acceso al código y evidencias

- **Repositorio:** https://github.com/johnny567w/UPS_Glam
- **Cómo levantarlo:** ver `README.md` (`docker compose up -d` en la raíz; la APK se configura en Ajustes con la URL del backend).
- **Evidencias:**
  - Pruebas funcionales: `pruebas-funcionales/resultados/`.
  - Pruebas de carga (k6): `load-tests/results/` (CSV, JSON, logs del backend y del servicio GPU, gráficas).
  - Micro-benchmark de la GPU: `load-tests/results/gpu_bench.csv` y `gpu_bench.md`.
  - Modelo de datos: `docs/MODELO_DATOS.md` y `supabase/*.sql`.
