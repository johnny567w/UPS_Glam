-- UPSGlam · esquema Supabase (adelanto). Ejecutar completo en: Dashboard > SQL Editor.
-- Es idempotente en lo posible; no borra datos existentes.

-- ============ Tablas ============
create table if not exists public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  username     text unique,
  display_name text,
  avatar_url   text,
  created_at   timestamptz not null default now()
);

create table if not exists public.filters (
  id            serial primary key,
  name          text not null unique,
  display_name  text not null,
  description   text,
  classification text not null,
  params_schema jsonb not null default '[]'::jsonb,
  enabled       boolean not null default true
);

create table if not exists public.processing_jobs (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references public.profiles(id) on delete cascade,
  filter_id     int  not null references public.filters(id),
  params        jsonb not null default '{}'::jsonb,
  original_path text,
  result_path   text,
  status        text not null check (status in ('PROCESSING','COMPLETED','FAILED')),
  error         text,
  width         int,
  height        int,
  block_dim     int[],
  grid_dim      int[],
  total_threads bigint,
  gpu_time_ms   numeric,
  created_at    timestamptz not null default now(),
  completed_at  timestamptz,
  constraint completed_requires_result check (status <> 'COMPLETED' or result_path is not null)
);
create index if not exists processing_jobs_user_created on public.processing_jobs(user_id, created_at desc);

create table if not exists public.posts (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles(id) on delete cascade,
  job_id     uuid not null unique references public.processing_jobs(id) on delete cascade,
  caption    text,
  created_at timestamptz not null default now()
);
create index if not exists posts_created on public.posts(created_at desc);

create table if not exists public.comments (
  id         uuid primary key default gen_random_uuid(),
  post_id    uuid not null references public.posts(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  content    text not null check (char_length(content) between 1 and 500),
  created_at timestamptz not null default now()
);

create table if not exists public.likes (
  id         uuid primary key default gen_random_uuid(),
  post_id    uuid not null references public.posts(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (post_id, user_id)
);

-- ============ Perfil automático al registrarse ============
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, coalesce(new.raw_user_meta_data->>'display_name', split_part(new.email, '@', 1)))
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ============ Catálogo de filtros (adelanto: 3 básicos) ============
insert into public.filters (name, display_name, description, classification, params_schema) values
 ('media','Media','Suavizado por promedio con máscara (2r+1)x(2r+1)','convolución',
  '[{"name":"radius","type":"int","default":2,"min":1,"max":7}]'),
 ('nitidez','Nitidez','Realce de detalle con máscara 3x3','convolución',
  '[{"name":"amount","type":"float","default":1.0,"min":0.0,"max":3.0}]'),
 ('laplaciano','Laplaciano','Detección de bordes con máscara 3x3','convolución',
  '[{"name":"gain","type":"float","default":1.0,"min":0.1,"max":4.0}]')
on conflict (name) do nothing;

-- ============ RLS ============
alter table public.profiles        enable row level security;
alter table public.filters         enable row level security;
alter table public.processing_jobs enable row level security;
alter table public.posts           enable row level security;
alter table public.comments        enable row level security;
alter table public.likes           enable row level security;

drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated using (true);
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists filters_select on public.filters;
create policy filters_select on public.filters for select to authenticated, anon using (enabled);

drop policy if exists jobs_select on public.processing_jobs;
create policy jobs_select on public.processing_jobs for select to authenticated using (user_id = auth.uid());
drop policy if exists jobs_insert on public.processing_jobs;
create policy jobs_insert on public.processing_jobs for insert to authenticated with check (user_id = auth.uid());

drop policy if exists posts_select on public.posts;
create policy posts_select on public.posts for select to authenticated using (true);
drop policy if exists posts_insert on public.posts;
create policy posts_insert on public.posts for insert to authenticated with check (
  user_id = auth.uid() and exists (select 1 from public.processing_jobs j where j.id = job_id and j.user_id = auth.uid() and j.status = 'COMPLETED'));
drop policy if exists posts_update on public.posts;
create policy posts_update on public.posts for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists posts_delete on public.posts;
create policy posts_delete on public.posts for delete to authenticated using (user_id = auth.uid());

drop policy if exists comments_select on public.comments;
create policy comments_select on public.comments for select to authenticated using (true);
drop policy if exists comments_insert on public.comments;
create policy comments_insert on public.comments for insert to authenticated with check (user_id = auth.uid());
drop policy if exists comments_update on public.comments;
create policy comments_update on public.comments for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists comments_delete on public.comments;
create policy comments_delete on public.comments for delete to authenticated using (user_id = auth.uid());

drop policy if exists likes_select on public.likes;
create policy likes_select on public.likes for select to authenticated using (true);
drop policy if exists likes_insert on public.likes;
create policy likes_insert on public.likes for insert to authenticated with check (user_id = auth.uid());
drop policy if exists likes_delete on public.likes;
create policy likes_delete on public.likes for delete to authenticated using (user_id = auth.uid());

-- ============ Storage ============
-- originals: privado (solo el dueño). results: público de lectura (para el feed), escritura solo del dueño.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
 ('originals','originals', false, 10485760, array['image/png','image/jpeg','image/webp']),
 ('results','results', true, 20971520, array['image/png'])
on conflict (id) do nothing;

-- Convención de ruta: <user_id>/<job_id>.<ext>  (el primer segmento debe ser el uid del usuario)
drop policy if exists storage_own_insert on storage.objects;
create policy storage_own_insert on storage.objects for insert to authenticated
  with check (bucket_id in ('originals','results') and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists storage_own_select on storage.objects;
create policy storage_own_select on storage.objects for select to authenticated
  using (bucket_id in ('originals','results') and ((storage.foldername(name))[1] = auth.uid()::text or bucket_id = 'results'));
drop policy if exists storage_own_update on storage.objects;
create policy storage_own_update on storage.objects for update to authenticated
  using (bucket_id in ('originals','results') and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists storage_own_delete on storage.objects;
create policy storage_own_delete on storage.objects for delete to authenticated
  using (bucket_id in ('originals','results') and (storage.foldername(name))[1] = auth.uid()::text);
