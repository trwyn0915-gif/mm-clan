-- Change Animal Rush conversion to 2,000,000 MM coins per 1,000 Animal Rush coins.
-- Preserve the existing risk/credibility discount, minimum balance, reservation,
-- idempotency, ledger entries, and all prior requests.
create or replace function private.mm_animal_conversion_request(p_animal_player_id text, p_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_owner constant uuid := 'c15a56c6-844f-4a3d-a667-7b13283a5856';
  v_existing private.mm_animal_conversion_requests%rowtype;
  v_player_id text;
  v_balance bigint;
  v_risk jsonb;
  v_risk_score integer;
  v_credibility integer;
  v_animal_coins bigint;
  v_animal_id text;
begin
  if v_actor is null then raise exception 'authentication_required' using errcode = '28000'; end if;
  if v_actor = v_owner then raise exception 'owner_conversion_not_allowed' using errcode = '42501'; end if;
  if p_request_id is null then raise exception 'request_id_required' using errcode = '22023'; end if;
  v_animal_id := pg_catalog.btrim(p_animal_player_id);
  if v_animal_id is null or pg_catalog.length(v_animal_id) < 2 or pg_catalog.length(v_animal_id) > 64
     or v_animal_id ~ '[[:cntrl:]]' then
    raise exception 'invalid_animal_player_id' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_request_id::text,0));
  select * into v_existing from private.mm_animal_conversion_requests where request_id=p_request_id;
  if found then
    if v_existing.user_id<>v_actor or v_existing.animal_player_id<>v_animal_id then
      raise exception 'request_id_conflict' using errcode='23505';
    end if;
    return pg_catalog.jsonb_build_object('success',true,'duplicate',true,'request_id',v_existing.request_id,
      'status',v_existing.status,'balance_reserved',v_existing.balance_reserved,'animal_coins_due',v_existing.animal_coins_due);
  end if;

  select ids.player_id into v_player_id from private.mm_player_ids ids where ids.user_id=v_actor;
  if v_player_id is null then raise exception 'mm_player_id_missing' using errcode='P0002'; end if;

  select w.balance into v_balance from private.mm_wallets w where w.user_id=v_actor for update;
  if not found then raise exception 'wallet_not_found' using errcode='P0002'; end if;
  if v_balance<25000000 then raise exception 'minimum_conversion_balance_required' using errcode='22003'; end if;
  if exists(select 1 from private.mm_animal_conversion_requests r where r.user_id=v_actor and r.status='pending') then
    raise exception 'active_conversion_exists' using errcode='55000';
  end if;

  v_risk := public.mm_get_public_player_risk_score(v_player_id);
  if coalesce((v_risk->>'success')::boolean,false) is not true
     or coalesce(v_risk->>'player_id','')<>v_player_id
     or coalesce((v_risk->>'score')::integer,-1) not between 0 and 10 then
    raise exception 'invalid_risk_review_result' using errcode='P0001';
  end if;

  -- Insufficient evidence must not apply a legacy/default penalty.
  if coalesce(v_risk->>'evidence_status','') = 'insufficient' then
    v_risk_score := 0;
  else
    v_risk_score := (v_risk->>'score')::integer;
  end if;
  v_credibility := 10-v_risk_score;

  -- New base rate: 2,000,000 MM coins = 1,000 Animal Rush coins.
  -- Existing credibility adjustment remains: full credibility yields the base rate.
  v_animal_coins := pg_catalog.floor((v_balance::numeric*v_credibility::numeric)/20000)::bigint;

  if v_animal_coins <= 0 then
    raise exception 'conversion_amount_zero_not_eligible' using errcode='22023';
  end if;

  update private.mm_wallets set balance=0,updated_at=pg_catalog.clock_timestamp() where user_id=v_actor;
  insert into private.mm_store_coin_ledger(user_id,delta,entry_type,reference_id,balance_after)
  values(v_actor,-v_balance,'animal_conversion_request',null,0);
  insert into private.mm_animal_conversion_requests(request_id,user_id,mm_player_id,animal_player_id,
    balance_reserved,risk_score,credibility_score,animal_coins_due)
  values(p_request_id,v_actor,v_player_id,v_animal_id,v_balance,v_risk_score,v_credibility,v_animal_coins);

  return pg_catalog.jsonb_build_object('success',true,'duplicate',false,'request_id',p_request_id,'status','pending',
    'balance_reserved',v_balance,'risk_score',v_risk_score,'credibility_score',v_credibility,
    'animal_coins_due',v_animal_coins,'balance_after',0);
end;
$function$;
