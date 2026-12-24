-- Reduce only the fee for newly published marketplace posts to 10M coins.
-- Preserve request idempotency, wallet locking, ledger writes, expiry, and all existing records.
create or replace function private.mm_market_create_ad(
  p_description text,p_image_path text,p_channel_url text,p_group_url text,p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid:=auth.uid();
  v_now timestamptz:=pg_catalog.clock_timestamp();
  v_balance bigint;
  v_new_balance bigint;
  v_ad_id bigint;
  v_existing private.mm_market_transactions%rowtype;
  v_fingerprint text;
  v_fee bigint:=10000000;
begin
  if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
  if p_request_id is null then raise exception 'request_id_required' using errcode='22023'; end if;
  if p_description is null or pg_catalog.char_length(pg_catalog.btrim(p_description))<1
     or pg_catalog.char_length(p_description)>1500 then
    raise exception 'invalid_market_description' using errcode='22023';
  end if;
  if p_image_path is null or p_image_path not like v_uid::text||'/%'
     or not exists(select 1 from storage.objects o where o.bucket_id='mm-market-images' and o.name=p_image_path) then
    raise exception 'invalid_market_image' using errcode='22023';
  end if;
  if not private.mm_market_valid_channel_url(p_channel_url) then
    raise exception 'invalid_market_channel_url' using errcode='22023';
  end if;
  if not private.mm_market_valid_group_url(p_group_url) then
    raise exception 'invalid_market_group_url' using errcode='22023';
  end if;
  v_fingerprint:=pg_catalog.md5(pg_catalog.concat_ws('|','publish',p_description,p_image_path,coalesce(p_channel_url,''),coalesce(p_group_url,'')));

  insert into private.mm_wallets(user_id) values(v_uid) on conflict(user_id) do nothing;
  select balance into v_balance from private.mm_wallets where user_id=v_uid for update;

  select * into v_existing from private.mm_market_transactions
  where user_id=v_uid and request_id=p_request_id;
  if found then
    if v_existing.request_fingerprint<>v_fingerprint then raise exception 'request_id_conflict' using errcode='22023'; end if;
    return pg_catalog.jsonb_build_object('success',true,'replayed',true,'ad_id',v_existing.ad_id,'balance',v_existing.balance_after,'cost',v_existing.amount);
  end if;

  if v_balance<v_fee then raise exception 'insufficient_coins' using errcode='22003'; end if;

  insert into private.mm_market_ads(owner_user_id,description,image_path,channel_url,group_url,created_at,updated_at,bumped_at,expires_at)
  values(v_uid,pg_catalog.btrim(p_description),p_image_path,p_channel_url,p_group_url,v_now,v_now,v_now,v_now+interval '7 days')
  returning id into v_ad_id;

  update private.mm_wallets set balance=balance-v_fee,updated_at=v_now
  where user_id=v_uid returning balance into v_new_balance;

  insert into private.mm_store_coin_ledger(user_id,delta,entry_type,reference_id,balance_after,created_at)
  values(v_uid,-v_fee,'market_ad_publish',v_ad_id,v_new_balance,v_now);

  insert into private.mm_market_transactions(user_id,request_id,request_fingerprint,action,ad_id,amount,balance_after,created_at)
  values(v_uid,p_request_id,v_fingerprint,'publish',v_ad_id,v_fee,v_new_balance,v_now);

  return pg_catalog.jsonb_build_object('success',true,'replayed',false,'ad_id',v_ad_id,'balance',v_new_balance,'cost',v_fee,'expires_at',v_now+interval '7 days');
end
$function$;
