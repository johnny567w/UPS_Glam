-- UPSGlam · migración 002: módulo social (publicaciones, likes, comentarios).
-- Ejecutar DESPUÉS de schema.sql en: Dashboard > SQL Editor. Es idempotente y no borra datos.

-- Los trabajos son privados del dueño, pero si se publicaron, cualquiera autenticado
-- puede leer la fila (necesario para mostrar la imagen y las métricas en el feed).
drop policy if exists jobs_select_published on public.processing_jobs;
create policy jobs_select_published on public.processing_jobs for select to authenticated
  using (exists (select 1 from public.posts p where p.job_id = processing_jobs.id));

-- Fecha de edición y límite del pie de foto (como Instagram: 2200 caracteres).
alter table public.posts add column if not exists updated_at timestamptz;
do $$ begin
  alter table public.posts add constraint posts_caption_len check (caption is null or char_length(caption) <= 2200);
exception when duplicate_object then null; end $$;

-- Índices para el feed y los contadores.
create index if not exists comments_post_created on public.comments(post_id, created_at);
create index if not exists likes_post on public.likes(post_id);
create index if not exists posts_user_created on public.posts(user_id, created_at desc);
