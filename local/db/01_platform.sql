-- Plateforme minimale compatible Supabase (démo locale uniquement)
create schema if not exists extensions;
create extension if not exists pgcrypto schema extensions;
do $$ begin create role anon nologin noinherit; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin noinherit; exception when duplicate_object then null; end $$;
do $$ begin create role service_role nologin noinherit bypassrls; exception when duplicate_object then null; end $$;
do $$ begin create role authenticator login noinherit password 'authenticator-local-only'; exception when duplicate_object then null; end $$;
grant anon, authenticated, service_role to authenticator;
create schema if not exists auth;
create table auth.users (id uuid primary key default gen_random_uuid(), email text unique not null, encrypted_password text not null, created_at timestamptz not null default now());
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
create function auth.uid() returns uuid language sql stable as $$ select nullif(auth.jwt() ->> 'sub', '')::uuid $$;
create function auth.role() returns text language sql stable as $$ select nullif(auth.jwt() ->> 'role', '') $$;
grant usage on schema auth to anon, authenticated;
grant execute on function auth.jwt(), auth.uid(), auth.role() to anon, authenticated;
-- Stockage : non fourni en local (le dépôt de documents est désactivé)
create schema if not exists storage;
create table storage.buckets (id text primary key, name text, public bool, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects (id uuid default gen_random_uuid(), bucket_id text, name text, owner_id text); alter table storage.objects enable row level security;
create function storage.foldername(n text) returns text[] language sql as $$ select string_to_array(n, '/') $$;
create schema if not exists public;
grant usage on schema public to anon, authenticated;
alter default privileges in schema public grant all on tables to authenticated, anon;
alter default privileges in schema public grant all on sequences to authenticated, anon;
alter default privileges in schema public grant execute on functions to public;
