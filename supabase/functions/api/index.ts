// Supabase Edge Function: single authenticated API router for Algendy Group.
// Configure SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, and OWNER_BOOTSTRAP_SECRET as function secrets.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-device-token', 'Access-Control-Allow-Methods': 'POST, OPTIONS' };
const supabase = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
const sha = async (s: string) => Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s)))).map(x => x.toString(16).padStart(2,'0')).join('');
const randomToken = (n=32) => { const b=crypto.getRandomValues(new Uint8Array(n)); return btoa(String.fromCharCode(...b)).replaceAll('+','-').replaceAll('/','_').replaceAll('=',''); };
const randomCode = () => { const alphabet='ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; const b=crypto.getRandomValues(new Uint8Array(8)); return Array.from(b,x=>alphabet[x%alphabet.length]).join(''); };
const getDevice = async (req: Request) => { const token=req.headers.get('x-device-token')?.trim() ?? ''; if(!token) return null; const hash=await sha(token); const {data,error}=await supabase.from('store_devices').select('id,store_id,role,revoked_at').eq('credential_hash',hash).is('revoked_at',null).maybeSingle(); return error?null:data; };
Deno.serve(async req => {
  if(req.method==='OPTIONS') return new Response('ok',{headers:cors});
  if(req.method!=='POST') return json({error:'method_not_allowed'},405);
  try {
    const body=await req.json(); const action=String(body.action??'');
    if(action==='create_store' || action==='get_my_store') {
      const bearer=req.headers.get('authorization')??'';
      const jwt=bearer.replace(/^Bearer\s+/i,'');
      if(!jwt) return json({error:'authentication_required'},401);
      const {data:{user},error:authError}=await supabase.auth.getUser(jwt);
      if(authError || !user) return json({error:'invalid_session'},401);
      const {data:owned,error:ownedError}=await supabase.from('store_owners').select('store_id,stores(id,name)').eq('user_id',user.id).maybeSingle();
      if(ownedError) throw ownedError;
      if(action==='get_my_store') return json({store:owned??null});
      if(owned) {
        const {data:existingStore,error:existingError}=await supabase.from('stores').select('id,name').eq('id',owned.store_id).single();
        if(existingError) throw existingError;
        const token=randomToken();
        const {data:device,error:deviceError}=await supabase.from('store_devices').insert({store_id:owned.store_id,device_name:String(body.device_name||'جهاز المدير').slice(0,80),role:'owner',credential_hash:await sha(token)}).select('id').single();
        if(deviceError) throw deviceError;
        return json({store_id:owned.store_id,store_name:existingStore.name,device_id:device.id,device_token:token});
      }
      const storeName=String(body.store_name??'').trim().slice(0,100);
      if(storeName.length<2) return json({error:'store_name_required'},400);
      const {data:store,error:storeError}=await supabase.from('stores').insert({name:storeName}).select('id,name').single();
      if(storeError) throw storeError;
      const token=randomToken();
      const {data:device,error:deviceError}=await supabase.from('store_devices').insert({store_id:store.id,device_name:String(body.device_name||'جهاز المدير').slice(0,80),role:'owner',credential_hash:await sha(token)}).select('id').single();
      if(deviceError) throw deviceError;
      const {error:ownerError}=await supabase.from('store_owners').insert({user_id:user.id,store_id:store.id});
      if(ownerError) throw ownerError;
      return json({store_id:store.id,store_name:store.name,device_id:device.id,device_token:token});
    }
    if(action==='pair_device') {
      const storeId=String(body.store_id??''); const code=String(body.join_code??'').replace(/\s/g,'').toUpperCase(); if(!storeId || code.length<6) return json({error:'invalid_request'},400);
      const token=randomToken(); const {data,error}=await supabase.rpc('consume_store_join_code',{p_store_id:storeId,p_code_hash:await sha(code),p_device_name:String(body.device_name||'جهاز عامل'),p_credential_hash:await sha(token)});
      if(error || !data?.length) return json({error:'invalid_or_expired_join_code'},403);
      return json({store_id:storeId,device_id:data[0].device_id,device_token:token});
    }
    const device=await getDevice(req); if(!device) return json({error:'device_unauthorized'},401);
    if(action==='create_join_code') {
      if(device.role!=='owner') return json({error:'owner_only'},403);
      const code=randomCode(); const maxUses=Math.max(1,Math.min(100,Number(body.max_uses)||1));
      const expiresAt=new Date(Date.now()+Math.max(5,Math.min(10080,Number(body.expires_minutes)||1440))*60000).toISOString();
      await supabase.from('store_join_codes').update({revoked_at:new Date().toISOString()}).eq('store_id',device.store_id).is('revoked_at',null);
      const {error}=await supabase.from('store_join_codes').insert({store_id:device.store_id,code_hash:await sha(code),max_uses:maxUses,expires_at:expiresAt}); if(error) throw error;
      return json({join_code:code,expires_at:expiresAt,max_uses:maxUses});
    }
    if(action==='device_status') {
      return json({store_id:device.store_id,device_id:device.id,role:device.role});
    }
    if(action==='list_devices') {
      if(device.role!=='owner') return json({error:'owner_only'},403);
      const {data,error}=await supabase.from('store_devices').select('id,device_name,role,created_at,last_seen_at,revoked_at').eq('store_id',device.store_id).order('created_at',{ascending:false}); if(error) throw error; return json({devices:data});
    }
    if(action==='revoke_device' || action==='restore_device') {
      if(device.role!=='owner') return json({error:'owner_only'},403);
      const target=String(body.device_id??'');
      if(!target || target===device.id) return json({error:'invalid_target_device'},400);
      const revokedAt=action==='revoke_device'?new Date().toISOString():null;
      const {data,error}=await supabase.from('store_devices').update({revoked_at:revokedAt}).eq('store_id',device.store_id).eq('id',target).neq('role','owner').select('id');
      if(error) throw error;
      if(!data?.length) return json({error:'device_not_found'},404);
      return json({ok:true,revoked:action==='revoke_device'});
    }
    if(action==='push_event') {
      const entityType=String(body.entity_type??'');
      const entityId=String(body.entity_id??'');
      const operation=String(body.operation??'');
      const payload={...(body.payload??{})};
      if(!['products','logs','invoices','invoice_items','cash_movements'].includes(entityType)) return json({error:'unsupported_entity'},400);
      if(device.role==='worker') {
        if(entityType==='invoices' && (payload.kind!=='بيع' || payload.status==='cancelled')) return json({error:'owner_only_purchase_and_invoice_control'},403);
        if(entityType==='logs' && payload.kind!=='بيع') return json({error:'owner_only_operation'},403);
        if(entityType==='cash_movements') {
          const isInvoiceIncome=payload.kind==='داخل' && String(payload.reason??'').startsWith('مبيعات فاتورة رقم');
          const isWorkerExpense=operation==='upsert' && payload.kind==='خارج' && String(payload.reason??'').trim().length>0 && Number(payload.amount)>0;
          if(!isInvoiceIncome && !isWorkerExpense) return json({error:'owner_only_cash_movement'},403);
        }
        if(entityType==='invoice_items') {
          const parentId=String(payload.invoice_id??'');
          const {data:parent}=await supabase.from('sync_events').select('payload').eq('store_id',device.store_id).eq('device_id',device.id).eq('entity_type','invoices').eq('entity_id',parentId).order('server_seq',{ascending:false}).limit(1).maybeSingle();
          if(!parent || parent.payload?.kind!=='بيع') return json({error:'owner_only_purchase_items'},403);
        }
        if(entityType==='products') {
          const {data:latest}=await supabase.from('sync_events').select('payload').eq('store_id',device.store_id).eq('entity_type','products').eq('entity_id',entityId).order('server_seq',{ascending:false}).limit(1).maybeSingle();
          if(!latest) return json({error:'worker_cannot_create_products'},403);
          const previous=Number(payload.previous_qty), next=Number(payload.qty);
          if(!Number.isFinite(previous)||!Number.isFinite(next)||next>previous) return json({error:'worker_stock_can_only_decrease_by_sales'},403);
          for(const key of ['name','retail','wholesale','cost_price']) {
            if(String(payload[key]??'')!==String(latest.payload?.[key]??'')) return json({error:'worker_cannot_edit_product_details'},403);
          }
          const current=Number(latest.payload?.qty??previous);
          const merged=current+(next-previous);
          if(merged<0) return json({error:'insufficient_shared_stock'},409);
          payload.qty=merged;
          payload.previous_qty=current;
        }
      } else if(entityType==='products' && payload.previous_qty!==undefined) {
        const {data:latest}=await supabase.from('sync_events').select('payload').eq('store_id',device.store_id).eq('entity_type','products').eq('entity_id',entityId).order('server_seq',{ascending:false}).limit(1).maybeSingle();
        if(latest) {
          const delta=Number(payload.qty)-Number(payload.previous_qty);
          payload.previous_qty=Number(latest.payload?.qty??payload.previous_qty);
          payload.qty=payload.previous_qty+delta;
        }
      }
      const {data,error}=await supabase.rpc('append_sync_event',{p_store_id:device.store_id,p_device_id:device.id,p_client_event_id:body.client_event_id,p_entity_type:entityType,p_entity_id:entityId,p_operation:operation,p_payload:payload});
      if(error) throw error;
      return json(data?.[0]??{});
    }
    if(action==='pull_events') {
      const after=Math.max(0,Number(body.after_seq)||0); const limit=Math.max(1,Math.min(500,Number(body.limit)||200));
      const {data,error}=await supabase.from('sync_events').select('id,client_event_id,device_id,entity_type,entity_id,operation,payload,created_at,server_seq').eq('store_id',device.store_id).gt('server_seq',after).order('server_seq',{ascending:true}).limit(limit); if(error) throw error; return json({events:data??[],next_seq:data?.length?data[data.length-1].server_seq:after});
    }
    return json({error:'unknown_action'},400);
  } catch(e) { console.error(e); return json({error:'server_error'},500); }
});
