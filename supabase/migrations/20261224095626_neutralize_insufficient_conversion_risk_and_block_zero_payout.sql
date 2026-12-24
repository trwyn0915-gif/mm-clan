create or replace function public.mm_get_public_player_risk_score(p_player_id text)
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_user_id uuid;
  v_player_id text;
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_count integer;
  v_balance bigint := 0;
  v_incoming bigint := 0;
  v_rejected bigint := 0;
  v_duplicates bigint := 0;
  v_rate_limited_batches bigint := 0;
  v_duplicate_events bigint := 0;
  v_max_10s integer := 0;
  v_max_60s integer := 0;
  v_peak_minutes bigint := 0;
  v_rate_events bigint := 0;
  v_reject_ratio numeric := 0;
  v_duplicate_ratio numeric := 0;
  v_raw_score integer := 0;
  v_public_score integer := 0;
  v_evidence_insufficient boolean := false;
begin
  if v_actor is null then raise exception 'authentication_required' using errcode = '28000'; end if;
  if p_player_id is null or pg_catalog.length(pg_catalog.btrim(p_player_id)) < 5
     or pg_catalog.length(pg_catalog.btrim(p_player_id)) > 64
     or pg_catalog.upper(pg_catalog.btrim(p_player_id)) !~ '^MM_[A-Z0-9_]{4,60}$' then
    raise exception 'invalid_player_id' using errcode = '22023';
  end if;
  insert into private.mm_public_risk_review_limits(actor_user_id,window_started_at,request_count)
  values(v_actor,v_now,1)
  on conflict(actor_user_id) do update
    set window_started_at = case when private.mm_public_risk_review_limits.window_started_at <= v_now - interval '1 minute' then v_now else private.mm_public_risk_review_limits.window_started_at end,
        request_count = case when private.mm_public_risk_review_limits.window_started_at <= v_now - interval '1 minute' then 1 else private.mm_public_risk_review_limits.request_count + 1 end
  returning request_count into v_count;
  if v_count > 8 then raise exception 'review_rate_limited' using errcode = 'P0001'; end if;
  select ids.user_id,ids.player_id into v_user_id,v_player_id from private.mm_player_ids ids
  where ids.player_id=pg_catalog.upper(pg_catalog.btrim(p_player_id));
  if v_user_id is null then raise exception 'player_not_found' using errcode = 'P0002'; end if;
  select coalesce((select w.balance from private.mm_wallets w where w.user_id=v_user_id),0) into v_balance;
  select coalesce(sum(a.incoming_count),0),coalesce(sum(a.rejected_count),0),coalesce(sum(a.duplicate_count),0),
         coalesce(sum(a.rate_limited_batches),0),coalesce(max(a.max_clicks_in_10s),0),coalesce(max(a.max_clicks_in_60s),0),
         count(*) filter(where a.max_clicks_in_10s >= 1350)
  into v_incoming,v_rejected,v_duplicates,v_rate_limited_batches,v_max_10s,v_max_60s,v_peak_minutes
  from private.mm_click_activity_minute a where a.user_id=v_user_id and a.minute_at >= v_now - interval '7 days';
  select count(*) filter(where e.event_type='click_rate_limited'),count(*) filter(where e.event_type='duplicate_click_request')
  into v_rate_events,v_duplicate_events from private.mm_security_events e
  where e.user_id=v_user_id and e.created_at >= v_now - interval '7 days';
  v_rate_events := greatest(v_rate_events,v_rate_limited_batches);
  v_duplicates := greatest(v_duplicates,v_duplicate_events);
  v_reject_ratio := case when v_incoming > 0 then v_rejected::numeric/v_incoming else 0 end;
  v_duplicate_ratio := case when v_incoming > 0 then v_duplicates::numeric/v_incoming else 0 end;
  if v_max_10s >= 1460 then v_raw_score:=v_raw_score+25; elsif v_max_10s >= 1350 then v_raw_score:=v_raw_score+15; end if;
  if v_max_60s >= 8625 then v_raw_score:=v_raw_score+25; elsif v_max_60s >= 7875 then v_raw_score:=v_raw_score+15; end if;
  if v_rejected >= 50 and v_reject_ratio >= 0.25 then v_raw_score:=v_raw_score+25; elsif v_rejected >= 50 and v_reject_ratio >= 0.10 then v_raw_score:=v_raw_score+15; end if;
  if v_duplicates >= 50 and v_duplicate_ratio >= 0.20 then v_raw_score:=v_raw_score+20; elsif v_duplicates >= 50 and v_duplicate_ratio >= 0.05 then v_raw_score:=v_raw_score+10; end if;
  if v_rate_events >= 30 then v_raw_score:=v_raw_score+20; elsif v_rate_events >= 10 then v_raw_score:=v_raw_score+10; end if;
  if v_peak_minutes >= 3 then v_raw_score:=v_raw_score+15; end if;
  v_public_score := least(10,pg_catalog.ceil(least(v_raw_score,100)::numeric/10)::integer);
  v_evidence_insufficient := v_incoming < 100 and v_public_score < 2;
  -- Insufficient evidence is neutral and must not reduce player credibility.
  if v_evidence_insufficient then v_public_score := 0; end if;
  return pg_catalog.jsonb_build_object('success',true,'player_id',v_player_id,'score',v_public_score,'coins',v_balance::text,
    'evidence_status',case when v_evidence_insufficient then 'insufficient' else 'available' end,
    'level',case when v_public_score >= 8 then 'high' when v_public_score >= 4 then 'medium' else 'low' end,'window_hours',168);
end;
$function$;

create or replace function private.mm_animal_conversion_request(p_animal_player_id text, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = ''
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
  if v_animal_id is null or pg_catalog.length(v_animal_id) < 2 or pg_catalog.length(v_animal_id) > 64 or v_animal_id ~ '[[:cntrl:]]' then
    raise exception 'invalid_animal_player_id' using errcode = '22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_request_id::text,0));
  select * into v_existing from private.mm_animal_conversion_requests where request_id=p_request_id;
  if found then
    if v_existing.user_id<>v_actor or v_existing.animal_player_id<>v_animal_id then raise exception 'request_id_conflict' using errcode='23505'; end if;
    return pg_catalog.jsonb_build_object('success',true,'duplicate',true,'request_id',v_existing.request_id,'status',v_existing.status,
      'balance_reserved',v_existing.balance_reserved,'animal_coins_due',v_existing.animal_coins_due);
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
  if coalesce((v_risk->>'success')::boolean,false) is not true or coalesce(v_risk->>'player_id','')<>v_player_id
     or coalesce((v_risk->>'score')::integer,-1) not between 0 and 10 then raise exception 'invalid_risk_review_result' using errcode='P0001'; end if;
  -- Neutralize any legacy/default penalty when the review explicitly says evidence is insufficient.
  if coalesce(v_risk->>'evidence_status','') = 'insufficient' then v_risk_score := 0;
  else v_risk_score := (v_risk->>'score')::integer; end if;
  v_credibility := 10-v_risk_score;
  v_animal_coins := pg_catalog.floor((v_balance::numeric*v_credibility::numeric)/10000)::bigint;
  -- Never reserve or debit a wallet for a zero-value conversion request.
  if v_animal_coins <= 0 then raise exception 'conversion_amount_zero_not_eligible' using errcode='22023'; end if;
  update private.mm_wallets set balance=0,updated_at=pg_catalog.clock_timestamp() where user_id=v_actor;
  insert into private.mm_store_coin_ledger(user_id,delta,entry_type,reference_id,balance_after)
  values(v_actor,-v_balance,'animal_conversion_request',null,0);
  insert into private.mm_animal_conversion_requests(request_id,user_id,mm_player_id,animal_player_id,balance_reserved,risk_score,credibility_score,animal_coins_due)
  values(p_request_id,v_actor,v_player_id,v_animal_id,v_balance,v_risk_score,v_credibility,v_animal_coins);
  return pg_catalog.jsonb_build_object('success',true,'duplicate',false,'request_id',p_request_id,'status','pending',
    'balance_reserved',v_balance,'risk_score',v_risk_score,'credibility_score',v_credibility,'animal_coins_due',v_animal_coins,'balance_after',0);
end;
$function$;