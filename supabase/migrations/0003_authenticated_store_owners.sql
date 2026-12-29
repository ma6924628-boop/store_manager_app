-- Link one authenticated Supabase account to its independently owned store.
create table if not exists public.store_owners (
  user_id uuid primary key references auth.users(id) on delete cascade,
  store_id uuid not null unique references public.stores(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.store_owners enable row level security;
revoke all on public.store_owners from anon, authenticated;
comment on table public.store_owners is 'Owner-to-store mapping. Read and write only through the authenticated API Edge Function using the service role.';
