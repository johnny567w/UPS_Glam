# UPSGlam — Modelo relacional (Supabase PostgreSQL)

Para reproducir las tablas, ejecutar en el SQL Editor de Supabase, en este orden:
1. `supabase/schema.sql`
2. `002_social.sql`
3. `003_filtros_divertidos.sql`
4. `004_seguidores.sql`

Todos los scripts son idempotentes.

![Diagrama entidad-relación](img/modelo_er.png)

La misma información en Mermaid (GitHub la dibuja directamente):

```mermaid
erDiagram
    AUTH_USERS ||--|| PROFILES : "1 a 1 (trigger handle_new_user)"
    PROFILES ||--o{ PROCESSING_JOBS : "solicita"
    FILTERS ||--o{ PROCESSING_JOBS : "se aplica en"
    PROCESSING_JOBS ||--o| POSTS : "se publica como (job_id único)"
    PROFILES ||--o{ POSTS : "publica"
    POSTS ||--o{ COMMENTS : "tiene"
    PROFILES ||--o{ COMMENTS : "escribe"
    POSTS ||--o{ LIKES : "recibe"
    PROFILES ||--o{ LIKES : "da"
    PROFILES ||--o{ FOLLOWS : "sigue (follower_id)"
    PROFILES ||--o{ FOLLOWS : "es seguido (following_id)"

    AUTH_USERS {
        uuid id PK "Supabase Auth (contraseñas)"
        text email
    }
    PROFILES {
        uuid id PK,FK "= auth.users.id, on delete cascade"
        text username UK "^[a-z0-9._]{3,30}$"
        text display_name
        text avatar_url
        text bio "<= 150"
        timestamptz created_at
    }
    FILTERS {
        serial id PK
        text name UK "media, nitidez, laplaciano, perrito, batalla, don_bosco"
        text display_name
        text description
        text classification "convolución / color / composición"
        jsonb params_schema "nombre, tipo, rango, defecto"
        boolean enabled
    }
    PROCESSING_JOBS {
        uuid id PK "= X-Request-Id hacia la GPU"
        uuid user_id FK
        int filter_id FK
        jsonb params
        text original_path "originals/<user_id>/<id>.<ext>"
        text result_path "results/<user_id>/<id>.png"
        text status "PROCESSING | COMPLETED | FAILED"
        text error
        int width
        int height
        int_array block_dim "[bx, by, bz]"
        int_array grid_dim "[gx, gy, gz]"
        bigint total_threads
        numeric gpu_time_ms "eventos CUDA"
        timestamptz created_at
        timestamptz completed_at
    }
    POSTS {
        uuid id PK
        uuid user_id FK
        uuid job_id FK,UK
        text caption "<= 2200"
        timestamptz created_at
        timestamptz updated_at
    }
    COMMENTS {
        uuid id PK
        uuid post_id FK
        uuid user_id FK
        text content "1..500"
        timestamptz created_at
    }
    LIKES {
        uuid id PK
        uuid post_id FK
        uuid user_id FK
        timestamptz created_at
    }
    FOLLOWS {
        uuid follower_id PK,FK
        uuid following_id PK,FK
        timestamptz created_at
    }
```

## Restricciones de integridad

| Tabla | Restricción |
|---|---|
| `processing_jobs` | `status in ('PROCESSING','COMPLETED','FAILED')` |
| `processing_jobs` | `completed_requires_result`: un job COMPLETED debe tener `result_path` |
| `posts` | `job_id` **único**: un resultado solo se publica una vez |
| `posts` | `caption` de 2200 caracteres como máximo |
| `likes` | `unique (post_id, user_id)`: un like por usuario |
| `comments` | `content` entre 1 y 500 caracteres |
| `follows` | PK `(follower_id, following_id)` |
| `follows` | `check (follower_id <> following_id)`: nadie se sigue a sí mismo |
| `profiles` | `username` único y con formato `^[a-z0-9._]{3,30}$` |
| `profiles` | `bio` de 150 caracteres como máximo |
| Todas las FK | `on delete cascade` hacia `profiles` o `posts`, salvo `filter_id`, que impide borrar un filtro en uso |

## Permisos (Row Level Security)

| Tabla | SELECT | INSERT | UPDATE / DELETE |
|---|---|---|---|
| `profiles` | todos los autenticados | trigger al registrarse | solo el propio (`id = auth.uid()`) |
| `filters` | autenticados y anónimos, solo los habilitados | — | — |
| `processing_jobs` | propios + los publicados | solo con `user_id = auth.uid()` | — |
| `posts` | todos | propio y con un job propio COMPLETED | solo el autor |
| `comments` | todos | `user_id = auth.uid()` | solo el autor |
| `likes` | todos | `user_id = auth.uid()` | DELETE solo el autor (no hay UPDATE) |
| `follows` | todos | `follower_id = auth.uid()` | solo el que sigue |

**Storage:**
- **Buckets:**
  - `originals`: privado, con URL firmada.
  - `results`: público.
  - `avatars`: público.
- **Escritura:** en los tres buckets solo se permite si la primera carpeta de la ruta es `auth.uid()`.
