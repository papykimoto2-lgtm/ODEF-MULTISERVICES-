-- Couche de compatibilité Supabase → Neon (Data API + Neon Auth).
-- auth.uid()/auth.jwt() fournis par pg_session_jwt ; rôle `authenticated` créé par la Data API.
do $$ begin create role anon nologin noinherit; exception when duplicate_object then null; end $$;          -- non utilisé par la Data API (rôle anonyme = `anonymous`)
do $$ begin create role service_role nologin noinherit bypassrls; exception when duplicate_object then null; end $$;

-- Utilisateurs : neon_auth."user" n'est pas lisible par le propriétaire de la base ; profiles.id (= `sub` du JWT) n'a donc pas de clé étrangère.
-- Le chargeur retire `references auth.users(id) on delete cascade` de la migration 0001. Les comptes sont gérés par les RPC d'accès (J11).

create schema if not exists storage;
create table if not exists storage.buckets (id text primary key, name text, public bool, file_size_limit bigint, allowed_mime_types text[]);
create table if not exists storage.objects (id uuid default gen_random_uuid(), bucket_id text, name text, owner_id text); alter table storage.objects enable row level security;
create or replace function storage.foldername(n text) returns text[] language sql as $$ select string_to_array(n, '/') $$;

grant usage on schema public to anon, authenticated;
alter default privileges in schema public grant all on tables to authenticated;
alter default privileges in schema public grant all on sequences to authenticated;
alter default privileges in schema public grant execute on functions to public;
