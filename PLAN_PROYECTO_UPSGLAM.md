# Plan Maestro del Proyecto — UPSGlam (Interciclo)

> **Estado:** Planificación únicamente (sin desarrollo implementado aún).  
> **Asignatura:** Computación Paralela · Período académico 69 · Universidad Politécnica Salesiana (20 puntos).  
> **Objetivo de este documento:** Plantear de forma completa todo lo que exige la rúbrica del proyecto **UPSGlam**, definir la **arquitectura híbrida de red con Tailscale** (servidor propio sin GPU + PC Windows con GPU NVIDIA) y delimitar claramente qué corresponde al **Adelanto** frente a la **Entrega Final**.

---

## 1. Reglas Críticas de Infraestructura y Convivencia en el Servidor

> [!CAUTION]
> **PROHIBIDO BORRAR, DETENER O MODIFICAR NADA EXISTENTE EN EL SERVIDOR.**  
> El servidor propio (`100.65.10.103`) ya aloja proyectos de tesis y almacenamiento personal. Cualquier componente que se despliegue allí debe quedar completamente aislado.

### 1.1. Reglas operativas en el servidor (`100.65.10.103`)
1. **Aislamiento de archivos:** Crear todo lo nuevo dentro de una carpeta dedicada (por ejemplo, `~/upsglam-interciclo/`), sin tocar directorios previos.
2. **Puertos exclusivos:** Antes de levantar cualquier servicio o contenedor, auditar los puertos ocupados (`ss -tulpn` y `docker ps`) y asignar **únicamente puertos libres** (por ejemplo, rango `18080–18099`, validando disponibilidad real antes de usarlos).
3. **Aislamiento Docker:** Nombrar explícitamente contenedores, imágenes, redes y volúmenes con el prefijo `upsglam_*`. **Nunca** ejecutar comandos globales destructivos (`docker system prune`, `docker volume prune`, `docker compose down` sobre otros proyectos).
4. **Acceso al servidor desde Windows (con Tailscale encendido en ambos equipos):**
   ```powershell
   ssh admin123@100.65.10.103
   ```
   - La llave SSH ya está configurada (no pide contraseña; solo `sudo` la solicita).
   - Si no conecta: verificar que la laptop/servidor esté encendida, con la tapa abierta, y con Tailscale activo en ambos equipos.
   - Las apps/servicios del servidor se consumen por Tailscale en: `http://100.65.10.103:<PUERTO>`.

---

## 2. Arquitectura Propuesta (Modo Adelanto Híbrido vs. Modo Entrega Final)

### 2.1. Hardware verificado del entorno local (PC Windows con GPU)
- **GPU detectada:** `NVIDIA GeForce GTX 1650` (4096 MiB VRAM, Driver `555.97`).
- **Servidor propio (`100.65.10.103`):** Sin tarjeta gráfica NVIDIA; actúa como host estable accesible vía Tailscale.

### 2.2. Modo Adelanto: Arquitectura Híbrida sobre Tailscale (IP fija para Flutter)
Para evitar estar cambiando direcciones IP en la app Flutter durante pruebas desde el teléfono, se aprovecha el servidor propio como punto de entrada fijo y se delega el procesamiento CUDA a esta PC Windows:

```text
[App Móvil Flutter (Android + Tailscale)]
          │
          │  HTTP/REST (IP fija: http://100.65.10.103:<PUERTO_BACKEND>)
          ▼
[Servidor Propio Linux - 100.65.10.103 (Sin GPU)]
  ├── Backend Java Spring WebFlux (puerto dedicado libre)
  │     ├── Conecta externamente a Supabase (Auth, PostgreSQL, Storage)
  │     └── Envía trabajos GPU vía Tailscale ──► GPU_SERVICE_URL
          │
          │  Tailscale (http://<IP_TAILSCALE_PC_WINDOWS>:<PUERTO_GPU>
          │             o túnel SSH inverso si se prefiere no abrir firewall)
          ▼
[PC Windows Local (NVIDIA GTX 1650 - 4 GB VRAM)]
  └── Servicio REST Python + PyCUDA (puerto dedicado, ej. 8090)
        └── Ejecuta los kernels CUDA reales en la GTX 1650
```

**Ventajas para el adelanto:**
- La URL que usa Flutter (`http://100.65.10.103:<PUERTO_BACKEND>`) se mantiene constante.
- El backend WebFlux y la integración con Supabase corren 24/7 (mientras el servidor esté encendido), y la PC Windows solo entra cuando se procesan filtros GPU.
- Todo se parametriza mediante la variable de entorno `GPU_SERVICE_URL` en el backend (cero IPs quemadas en código).

### 2.3. Modo Entrega Final: Requisito estricto de Docker Compose (Rúbrica §6)
> [!IMPORTANT]
> La rúbrica final exige explícitamente:
> 1. *"El backend deberá comunicarse con PyCUDA mediante el nombre del servicio en Docker Compose, sin usar `localhost` para esa comunicación entre contenedores."*
> 2. *"El servidor deberá contar con una GPU NVIDIA compatible."*

Por ello, aunque el **adelanto** opere en modo híbrido (`Servidor Tailscale → PC Windows GTX 1650`), **el código debe quedar preparado desde el día 1** para que en la **entrega/defensa final** se pueda levantar `docker-compose.yml` completo en un equipo con GPU NVIDIA (por ejemplo, esta PC Windows con Docker Desktop + soporte GPU NVIDIA en WSL2, o una máquina Linux con GPU) simplemente cambiando `GPU_SERVICE_URL=http://gpu-service:8000` en el `.env`.

---

## 3. Alcance Completo del Proyecto (Todo lo que exige la Rúbrica)

### Módulo 1 — Procesamiento de Imágenes con PyCUDA
1. Implementar **6 filtros o efectos** mediante **kernels propios** ejecutados en GPU con PyCUDA (variaciones del tamaño de una misma máscara no cuentan como filtros distintos):
   - **3 obligatorios base:**
     1. **Media** (suavizado/promedio).
     2. **Nitidez** (sharpening).
     3. **Laplaciano** (detección de bordes).
   - **3 adicionales distintos**, siendo **al menos 1 obligatorio con identidad UPS**:
     4. **Efecto institucional UPS (obligatorio):** debe incorporar logotipo, colores o composición institucional reconocible de la UPS y aplicar una **transformación real a la imagen en GPU mediante kernels propios** (puede combinar convolución, transformación de color y composición; las librerías solo pueden cargar el recurso gráfico del logo, no ejecutar el efecto en CPU).
     5. **Filtro adicional 2** (a definir, p. ej., Sobel/emboss, escala de grises/sepia parametrizado, viñeta/pixelado, inversión + brillo, etc.).
     6. **Filtro adicional 3** (a definir, distinto en naturaleza matemática a los anteriores).
2. Reglas técnicas de implementación:
   - Librerías (Pillow/OpenCV/NumPy) solo para lectura, decodificación, conversión de formato y escritura; **prohibido** sustituir kernels GPU por funciones de librería en CPU.
   - Documentar por cada filtro: operación matemática, parámetros configurables y rangos permitidos, coeficientes/máscaras, resultado esperado, tratamiento de bordes (clamp, zero-padding o replicate) y clasificación (convolución vs. transformación de color vs. composición).
   - Explicar arquitectura CUDA: distribución en `block` y `grid`, cálculo de coordenadas globales, validación de límites (`x < width && y < height`), tipos numéricos (`uint8`, `float32`, saturación/recorte `[0, 255]`), gestión de memoria y transferencias Host ↔ Device.

### Módulo 2 — Servicio REST de Procesamiento GPU (Python)
1. Exponer API REST en Python (p. ej., FastAPI + Uvicorn) que reciba imagen + filtro + parámetros, ejecute el kernel PyCUDA y permita obtener el resultado (respuesta directa o mediante `job_id` con consulta posterior).
2. **Trazabilidad y aislamiento:** asignar un `request_id`/`job_id` único a cada solicitud, registrar su estado y mantener separados buffers, archivos temporales y resultados por solicitud/usuario.
3. **Métricas obligatorias por procesamiento** (medidas con **eventos CUDA y sincronización**):
   - Filtro aplicado.
   - Ancho y alto de la imagen (`width`, `height`).
   - Dimensiones de `block` (`bx, by, bz`) y `grid` (`gx, gy, gz`).
   - Total de hilos lanzados (calculado con todas las dimensiones utilizadas).
   - Tiempo de ejecución del kernel o conjunto de kernels en GPU, con unidad (`ms`).
   - Estado del procesamiento (`COMPLETED`, `FAILED`, etc.).
   - En fallos previos al lanzamiento del kernel: marcar métricas como no disponibles (`null`) **sin inventar valores**.
4. **Validaciones y límites (ajustados a GTX 1650 de 4 GB VRAM):**
   - Validar formato real del archivo (magic bytes / cabecera real, no solo extensión), dimensiones máximas permitidas, peso máximo en MB, nombre de filtro válido y rangos de parámetros.
   - Devolver errores claros y descriptivos (`400`/`413`/`422`).
5. **Concurrencia y contexto CUDA:**
   - Definir y documentar política explícita ante solicitudes simultáneas (cola FIFO / semáforo / rechazo controlado con límite de capacidad `429`/`503`), explicando el comportamiento real del contexto CUDA en Python.
   - Gestionar inicialización/liberación de memoria GPU (`drv.mem_alloc` / `free`) y errores CUDA.
   - **Prohibido fallback silencioso a CPU:** si no hay GPU disponible o falla CUDA, devolver diagnóstico explícito de error.

### Módulo 3 — Backend Reactivo con Java Spring WebFlux y Supabase
1. **Backend integrador reactivo (Spring WebFlux):**
   - No limitarse a CRUD básico: orquestar autenticación, almacenamiento, procesamiento GPU, historial y red social.
   - Aplicar programación no bloqueante (`Mono`, `Flux`, `WebClient`); documentar manejo de timeouts, errores, backpressure y aislamiento de cualquier operación bloqueante (`Schedulers.boundedElastic()`) si llegara a existir.
2. **Supabase Auth:**
   - Registro, inicio de sesión, cierre de sesión, obtención de usuario autenticado y validación de JWT en todas las rutas protegidas.
   - Vincular el `user_id` de Auth con la tabla de perfiles en PostgreSQL.
3. **Modelo relacional en PostgreSQL (Supabase):**
   - Tablas requeridas con PK, FK y restricciones de integridad:
     - `profiles` (usuarios/perfiles).
     - `filters` (catálogo de los 6 filtros, descripción y esquema de parámetros).
     - `processing_jobs` (solicitudes, usuario, filtro, parámetros, URLs original/resultado, estado, error, y métricas GPU: `width`, `height`, `block_dim`, `grid_dim`, `total_threads`, `gpu_time_ms`).
     - `posts` (publicaciones asociadas a usuario y resultado).
     - `comments` (comentarios por publicación y usuario).
     - `likes` (restricción única `(post_id, user_id)` para evitar duplicados).
4. **Funcionalidades REST y tiempo real:**
   - Consumo del servicio Python GPU manteniendo correspondencia exacta usuario ↔ solicitud ↔ imagen original ↔ parámetros ↔ resultado.
   - Consulta de perfil e historial propio del usuario (originales, resultados, filtros, estados y métricas).
   - CRUD de publicaciones propias (editar/eliminar validando propiedad del recurso).
   - Feed cronológico, likes y comentarios con **actualización en tiempo real** (Supabase Realtime / WebSocket / SSE).
   - Documentación completa de endpoints REST (rutas, payloads, respuestas y códigos de error).

### Módulo 4 — Almacenamiento y Distribución de Imágenes (Supabase Storage)
1. Almacenar imágenes originales y procesadas en **Supabase Storage** y guardar sus rutas/referencias en PostgreSQL.
2. Configurar buckets y permisos coherentes (URLs públicas para feed compartido o URLs firmadas para recursos privados), impidiendo que un usuario sobrescriba o elimine archivos de otro.
3. Documentar el ciclo de vida y limpieza de archivos temporales locales y el manejo cuando un procesamiento falla (no registrar ni publicar resultados corruptos o inexistentes).

### Módulo 5 — Aplicación Móvil Flutter (Obligatoria + APK Android)
> [!NOTE]
> La rúbrica especifica que **una app web o Swagger/Postman NO sustituyen a Flutter**, y se debe entregar una **APK instalable para Android**.

1. **Autenticación y perfil:** registro, login, logout, visualización/edición básica de perfil.
2. **Historial de procesamiento:** listado de trabajos propios con filtro aplicado, estado, imagen original, resultado y métricas GPU.
3. **Editor / Procesamiento GPU:** selección de imagen (galería/cámara), selección entre los 6 filtros (incluido efecto UPS), configuración de parámetros válidos, indicador de progreso/estado, manejo claro de errores y **prevención de envíos duplicados accidentales** (bloqueo de botón / debounce / estado en curso).
4. **Comparación y guardado:** visualizar imagen original vs. procesada, y descargar/guardar el resultado en el dispositivo.
5. **Módulo social:** publicar resultado en el feed cronológico, gestionar (editar/eliminar) publicaciones propias, dar likes y comentar con **actualización en tiempo real**.
6. **URL de API configurable en la app:** pantalla o ajuste accesible para cambiar la URL base del backend (ej. `http://100.65.10.103:<PUERTO_BACKEND>` o entorno de defensa) sin recompilar la APK.

### Módulo 6 — Integración, Docker Compose y Documentación
1. `Dockerfile` para `webflux-backend` y `Dockerfile` para `pycuda-service` (con imagen base NVIDIA CUDA compatible con PyCUDA).
2. `docker-compose.yml` coordinando red interna, puertos, `depends_on`, variables de entorno y reserva/acceso a GPU (`deploy.resources.reservations.devices` / runtime NVIDIA), comunicándose por nombre de servicio (`http://pycuda-service:...`) sin `localhost`.
3. `.env.example` (sin credenciales reales) y `README.md` con configuración de Supabase, variables de entorno y comandos para construir, levantar y probar.
4. Documentar especificaciones exactas de hardware y software: GPU, CPU, RAM, SO, versión de driver NVIDIA, CUDA Toolkit, Python, PyCUDA, Java, Spring Boot/WebFlux, Flutter y Docker/NVIDIA Container Toolkit.
5. Mantener todos los secretos (Service Role Key, DB credentials, etc.) fuera del repositorio y fuera de la APK.

### Módulo 7 — Validación Funcional (Matriz de Evidencias)
Documentar entradas, pasos, resultado esperado, resultado obtenido y evidencia para los **8 escenarios obligatorios**:
1. **Filtros y efecto UPS:** pruebas unitarias con matrices pequeñas de resultado conocido + imágenes representativas (comparando valores previos al recorte cuando aplique; verificando región afectada y regla de mezcla del efecto UPS).
2. **Uso real de GPU:** trazas y logs vinculados por `request_id` que demuestren ejecución real de kernels PyCUDA (no basta captura de `nvidia-smi`).
3. **Flujo completo desde APK:** login → cargar → procesar → visualizar → guardar/descargar → publicar → ver en feed.
4. **Aislamiento multiusuario:** dos usuarios enviando imágenes distintas simultáneamente, comprobando que cada uno recibe su resultado correcto.
5. **Entradas inválidas:** archivo corrupto/falso (ej. `.txt` renombrado a `.png`), imagen que excede límites, filtro inexistente y parámetros fuera de rango.
6. **Acceso y funciones sociales:** verificación de permisos de edición/borrado y actualización en tiempo real de likes/comentarios entre dos sesiones activas.
7. **Historial, métricas y modelo relacional:** verificar persistencia de `block`, `grid`, `total_threads`, `gpu_time_ms` y contraste contra logs del servicio GPU.
8. **Recuperación ante fallos:** provocar error controlado y comprobar que el sistema atiende normalmente solicitudes válidas posteriores sin registrar el fallo como exitoso.

### Módulo 8 — Pruebas Automatizadas de Carga, Estrés y Recuperación (JMeter / k6)
1. **Herramienta:** plan ejecutable en **k6** o **Apache JMeter** (JUnit no sustituye) contra los endpoints reales de la app (incluyendo autenticación, WebFlux, Supabase y PyCUDA, y midiendo hasta tener el **resultado final descargable**, incluyendo polling si aplica).
2. **Escenario representativo fijo:** definir y justificar imagen, resolución, filtro y parámetros base.
3. **Etapas obligatorias:**
   - **Calentamiento (warm-up):** separado de las métricas principales.
   - **Carga:** 3 niveles crecientes de usuarios simultáneos durante intervalos definidos + repetición del escenario principal para comprobar consistencia.
   - **Estrés:** incremento progresivo hasta degradación significativa o límite documentado con criterio de parada definido previamente.
   - **Recuperación:** reducción de carga post-estrés y verificación de retorno a estabilidad e integridad de correspondencia usuario-resultado.
4. **Métricas y análisis:**
   - Mediana y **percentil 95 (P95)** del tiempo de procesamiento completo, throughput (exitosos/s), conteo y % de errores/rechazos, separación de métricas HTTP vs. procesamiento completo.
   - Correlación por `request_id` con el tiempo GPU (eventos CUDA) para determinar si los cuellos de botella provienen del cálculo GPU, colas/esperas, WebFlux o Supabase.
   - Entregables: script JMeter/k6, instrucciones, datos de prueba, CSV/JSON exportados, gráficas y respuestas sustentadas a las 5 preguntas de análisis de la rúbrica.

---

## 4. Plan por Fases: ¿Qué se hace en el ADELANTO vs. qué queda para después?

Dado que este primer esfuerzo es un **adelanto funcional**, conviene dividir el trabajo en fases claras para llegar al avance con una base sólida, demostrable y sin retrabajo:

### Fase 1 — Alcance recomendado para el ADELANTO (Meta inmediata)
| Área | Qué dejar planteado/implementado en el adelanto | Criterio de verificación del adelanto |
| :--- | :--- | :--- |
| **Infraestructura & Red** | Auditar puertos libres en `100.65.10.103` (sin tocar tesis/almacenamiento). Definir carpeta aislada y variables de entorno (`GPU_SERVICE_URL`). Establecer enlace Tailscale entre Servidor (`100.65.10.103`) y PC Windows (`GTX 1650`). | `ssh admin123@100.65.10.103` operativo, puertos verificados, conectividad bidireccional Servidor ↔ PC GPU probada. |
| **Supabase** | Crear proyecto en Supabase, definir y aplicar esquema PostgreSQL (`profiles`, `filters`, `processing_jobs`, `posts`, `comments`, `likes`), crear buckets en Storage y reglas básicas de Auth/permisos. | Tablas creadas con FK, usuario de prueba registrado vía Supabase Auth y bucket operativo. |
| **PyCUDA (PC Windows)** | Levantar servicio REST Python mínimo con manejo explícito de contexto CUDA, validación de imagen y al menos **los 3 filtros base** (`media`, `nitidez`, `laplaciano`) + boceto del **efecto UPS**, devolviendo métricas reales por eventos CUDA (`block`, `grid`, `total_threads`, `gpu_time_ms`). | Petición HTTP con imagen de prueba devuelve imagen filtrada y métricas CUDA reales desde la GTX 1650. |
| **Backend WebFlux (Servidor)** | Esqueleto Spring WebFlux corriendo en puerto libre de `100.65.10.103`: validación de JWT Supabase, endpoint de procesamiento que llama a `GPU_SERVICE_URL`, sube original/resultado a Supabase Storage y persiste el registro en `processing_jobs`. | Endpoint protegido procesa una imagen de punta a punta y guarda historial en PostgreSQL. |
| **Flutter (Base móvil)** | Esqueleto de la app móvil con: configuración de URL de API (apuntando por defecto a `http://100.65.10.103:<PUERTO>`), login/registro, pantalla de carga de imagen + selector de filtros disponibles en el adelanto y visualización del resultado. | Demostración en celular (con Tailscale activo) enviando imagen al servidor fijo y mostrando el resultado procesado por la GTX 1650. |

### Fase 2 — Completar Funcionalidad Core (Post-adelanto)
- Completar los **6 filtros PyCUDA** finales (pulir el efecto institucional UPS con kernel propio verificable y los otros 2 filtros adicionales).
- Implementar política formal de concurrencia/cola en el servicio Python y validaciones estrictas (magic bytes, límites VRAM, errores sin fallback a CPU).
- Completar módulo social en WebFlux y Flutter: CRUD de publicaciones propias, feed cronológico, descarga/guardado local, historial detallado con métricas y **likes/comentarios en tiempo real**.
- Prevenir envíos duplicados en Flutter y completar validaciones de permisos en Supabase Storage/RLS.

### Fase 3 — Contenerización Unificada, Pruebas y Entrega Final
- Construir y probar `Dockerfile` + `docker-compose.yml` unificado (`webflux-backend` + `pycuda-service` hablando por nombre de servicio y con GPU expuesta al contenedor), `.env.example` y `README.md`.
- Generar **APK instalable** de Android probada en dispositivo físico distinto al servidor.
- Ejecutar y documentar la matriz completa de **8 pruebas funcionales**.
- Diseñar y ejecutar el plan de **k6 o JMeter** (warm-up, 3 niveles de carga + repetición, estrés, recuperación), exportar CSV/JSON, generar gráficas y redactar el informe técnico con análisis de cuellos de botella y respuestas a las 5 preguntas de la rúbrica.

---

## 5. Checklist de Decisiones Pendientes antes de Empezar a Programar

Antes de escribir la primera línea de código del adelanto, definir:
1. **Puertos libres exactos:** revisar en `100.65.10.103` qué puertos están libres para asignar al backend WebFlux (y verificar puerto libre en PC Windows para PyCUDA).
2. **Lista exacta de los 6 filtros:** confirmar los 3 adicionales (`Efecto UPS` + 2 filtros adicionales) y sus parámetros ajustables desde Flutter.
3. **Mecanismo de comunicación Servidor → PC GPU en el adelanto:** conexión directa por IP Tailscale de la PC Windows (abriendo solo el puerto del servicio GPU en Firewall para Tailscale) vs. túnel SSH inverso desde la PC Windows hacia el servidor.
4. **Herramienta de pruebas de carga (Fase 3):** elegir entre **k6** o **Apache JMeter**.
5. **Estrategia de tiempo real para likes/comentarios:** suscripción directa desde Flutter a Supabase Realtime vs. SSE/WebSocket expuesto desde Spring WebFlux.
