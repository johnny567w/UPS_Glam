-- UPSGlam · migración 004: seguidores, biografía, foto de perfil y filtros básicos al máximo.
-- Ejecutar en: Dashboard > SQL Editor. Idempotente y no borra datos.

-- ============ Seguidores ============
create table if not exists public.follows (
  follower_id  uuid not null references public.profiles(id) on delete cascade,
  following_id uuid not null references public.profiles(id) on delete cascade,
  created_at   timestamptz not null default now(),
  primary key (follower_id, following_id),
  constraint follows_not_self check (follower_id <> following_id)
);
create index if not exists follows_following on public.follows(following_id);

alter table public.follows enable row level security;
drop policy if exists follows_select on public.follows;
create policy follows_select on public.follows for select to authenticated using (true);
drop policy if exists follows_insert on public.follows;
create policy follows_insert on public.follows for insert to authenticated with check (follower_id = auth.uid());
drop policy if exists follows_delete on public.follows;
create policy follows_delete on public.follows for delete to authenticated using (follower_id = auth.uid());

-- ============ Perfil: biografía y formato del nombre de usuario ============
alter table public.profiles add column if not exists bio text;
do $$ begin
  alter table public.profiles add constraint profiles_bio_len check (bio is null or char_length(bio) <= 150);
exception when duplicate_object then null; end $$;
do $$ begin
  -- NOT VALID: no revisa filas antiguas, solo las nuevas/actualizadas.
  alter table public.profiles add constraint profiles_username_format
    check (username is null or username ~ '^[a-z0-9._]{3,30}$') not valid;
exception when duplicate_object then null; end $$;

-- ============ Foto de perfil (bucket público, cada uno escribe solo en su carpeta) ============
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
 ('avatars', 'avatars', true, 5242880, array['image/png','image/jpeg','image/webp'])
on conflict (id) do nothing;

drop policy if exists avatars_insert on storage.objects;
create policy avatars_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists avatars_select on storage.objects;
create policy avatars_select on storage.objects for select to authenticated using (bucket_id = 'avatars');
drop policy if exists avatars_delete on storage.objects;
create policy avatars_delete on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);

-- ============ Filtros básicos: sin ajustes en la app, se aplican con la intensidad máxima ============
update public.filters set params_schema = '[{"name":"radius","type":"int","default":7,"min":1,"max":7}]' where name = 'media';
update public.filters set params_schema = '[{"name":"amount","type":"float","default":3.0,"min":0.0,"max":3.0}]' where name = 'nitidez';
update public.filters set params_schema = '[{"name":"gain","type":"float","default":4.0,"min":0.1,"max":4.0}]' where name = 'laplaciano';
