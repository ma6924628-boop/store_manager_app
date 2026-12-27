-- Algendy Group device-sync foundation (Supabase/Postgres)
-- Privileged operations must be performed by trusted Edge Functions.
-- Never place a Supabase service-role key in the Flutter application.
create extension if not exists pgcrypto;
create table if not exists public.stores (id uuid primary key default gen_random_uuid(), name text not null default 'Algendy Group', created_at timestamptz not null default now(), next_sync_seq bigint not null default 0);
create table if not exists public.store_devices (id uuid primary key default gen_random_uuid(), store_id uuid not null references public.stores(id) on delete cascade, device_name text not null, role text not null default 'worker' check (role in ('owner','worker')), credential_hash text not null, created_at timestamptz not null default now(), last_seen_at timestamptz, revoked_at timestamptz, unique (store_id, id));
create index if not exists store_devices_store_active_idx on public.store_devices(store_id) where revoked_at is null;
create table if not exists public.store_join_codes (id uuid primary key default gen_random_uuid(), store_id uuid not null references public.stores(id) on delete cascade, code_hash text not null, created_at timestamptz not null default now(), expires_at timestamptz, max_uses integer not null default 1 check (max_uses > 0), uses integer not null default 0 check (uses >= 0), revoked_at timestamptz, check (uses <= max_uses));
create index if not exists store_join_codes_store_idx on public.store_join_codes(store_id, created_at desc);
create table if not exists public.sync_events (id bigint generated always as identity primary key, store_id uuid not null references public.stores(id) on delete cascade, device_id uuid not null, client_event_id uuid not null, entity_type text not null, entity_id text not null, operation text not null check (operation in ('upsert','delete')), payload jsonb not null default '{}'::jsonb, created_at timestamptz not null default now(), server_seq bigint not null, unique (store_id, device_id, client_event_id), unique (store_id, server_seq), foreign key (store_id, device_id) references public.store_devices(store_id, id));
create index if not exists sync_events_pull_idx on public.sync_events(store_id, server_seq);
alter table public.stores enable row level security;
alter table public.store_devices enable row level security;
alter table public.store_join_codes enable row level security;
alter table public.sync_events enable row level security;
revoke all on public.stores from anon, authenticated;
revoke all on public.store_devices from anon, authenticated;
revoke all on public.store_join_codes from anon, authenticated;
revoke all on public.sync_events from anon, authenticated;
comment on table public.sync_events is 'Append-only store change stream; clients never write directly.';
comment on table public.store_join_codes is 'Hashed, revocable worker-join codes; raw codes are never persisted.';
