-- The API Edge Function uses the service role for all trusted store operations.
-- Keep anon and authenticated access revoked; grant only the operations used by the function.
grant select, insert on table public.stores to service_role;
grant select, insert, update on table public.store_devices to service_role;
grant select, insert, update on table public.store_join_codes to service_role;
grant select on table public.sync_events to service_role;
