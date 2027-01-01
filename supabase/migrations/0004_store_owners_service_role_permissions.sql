-- Allow the trusted Edge Function (service_role) to look up and create owner mappings.
-- The table remains inaccessible to anon and authenticated clients.
grant select, insert on table public.store_owners to service_role;
