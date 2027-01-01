create or replace function public.consume_store_join_code(
  p_store_id uuid, p_code_hash text, p_device_name text, p_credential_hash text
) returns table(device_id uuid, store_id uuid)
language plpgsql security definer set search_path = public as $$
declare v_code public.store_join_codes%rowtype; v_device_id uuid;
begin
  select * into v_code from public.store_join_codes
   where store_join_codes.store_id = p_store_id
     and store_join_codes.code_hash = p_code_hash
     and store_join_codes.revoked_at is null
     and (store_join_codes.expires_at is null or store_join_codes.expires_at > now())
     and store_join_codes.uses < store_join_codes.max_uses
   order by created_at desc limit 1 for update;
  if not found then raise exception 'invalid_or_expired_join_code'; end if;
  update public.store_join_codes set uses = uses + 1 where id = v_code.id;
  insert into public.store_devices(store_id, device_name, role, credential_hash)
    values (p_store_id, left(trim(p_device_name), 80), 'worker', p_credential_hash)
    returning id into v_device_id;
  return query select v_device_id, p_store_id;
end; $$;
revoke all on function public.consume_store_join_code(uuid,text,text,text) from public, anon, authenticated;
grant execute on function public.consume_store_join_code(uuid,text,text,text) to service_role;

create or replace function public.append_sync_event(
  p_store_id uuid, p_device_id uuid, p_client_event_id uuid,
  p_entity_type text, p_entity_id text, p_operation text, p_payload jsonb
) returns table(server_seq bigint, event_id bigint, duplicate boolean)
language plpgsql security definer set search_path = public as $$
declare v_seq bigint; v_id bigint; v_existing public.sync_events%rowtype;
begin
  if not exists (select 1 from public.store_devices d where d.id=p_device_id and d.store_id=p_store_id and d.revoked_at is null) then
    raise exception 'device_revoked_or_unknown';
  end if;
  select * into v_existing from public.sync_events e
   where e.store_id=p_store_id and e.device_id=p_device_id and e.client_event_id=p_client_event_id;
  if found then return query select v_existing.server_seq, v_existing.id, true; return; end if;
  update public.stores set next_sync_seq=next_sync_seq+1 where id=p_store_id returning next_sync_seq into v_seq;
  if v_seq is null then raise exception 'store_not_found'; end if;
  insert into public.sync_events(store_id,device_id,client_event_id,entity_type,entity_id,operation,payload,server_seq)
    values(p_store_id,p_device_id,p_client_event_id,p_entity_type,p_entity_id,p_operation,coalesce(p_payload,'{}'::jsonb),v_seq)
    returning id into v_id;
  return query select v_seq, v_id, false;
end; $$;
revoke all on function public.append_sync_event(uuid,uuid,uuid,text,text,text,jsonb) from public, anon, authenticated;
grant execute on function public.append_sync_event(uuid,uuid,uuid,text,text,text,jsonb) to service_role;
