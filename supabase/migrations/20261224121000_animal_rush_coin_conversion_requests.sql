-- Secure Animal Rush coin conversion requests.
-- All wallet debits/refunds and request state transitions are atomic server-side operations.

create table if not exists private.mm_animal_conversion_requests (
  request_id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  mm_player_id text not null,
  animal_player_id text not null,
  balance_reserved bigint not null check (balance_reserved >= 25000000),
  risk_score smallint not null check (risk_score between 0 and 10),
  credibility_score smallint not null check (credibility_score between 0 and 10),
  animal_coins_due bigint not null check (animal_coins_due >= 0),
  animal_coins_paid bigint not null default 0 check (animal_coins_paid >= 0),
  coins_refunded bigint not null default 0 check (coins_refunded >= 0),
  status text not null default 'pending'
    check (status in ('pending','paid','partial','cancelled')),
  admin_user_id uuid references auth.users(id),
  admin_action_at timestamptz,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp()
);

create unique index if not exists mm_animal_conversion_one_pending_per_user
  on private.mm_animal_conversion_requests(user_id)
  where status = 'pending';

create index if not exists mm_animal_conversion_recent_user
  on private.mm_animal_conversion_requests(user_id, created_at desc);

create index if not exists mm_animal_conversion_recent_status
  on private.mm_animal_conversion_requests(status, created_at desc);

alter table private.mm_animal_conversion_requests enable row level security;
revoke all on table private.mm_animal_conversion_requests from public, anon, authenticated, service_role;

alter table private.mm_store_coin_ledger
  drop constraint if exists mm_store_coin_ledger_entry_type_check;

alter table private.mm_store_coin_ledger
  add constraint mm_store_coin_ledger_entry_type_check
  check (entry_type = any (array[
    'daily_reward',
    'gift_code_create',
    'gift_code_redeem',
    'gift_code_expired_burn',
    'admin_credit',
    'owner_adjustment',
    'owner_player_zero',
    'mission_reward',
    'market_ad_publish',
    'market_ad_edit',
    'market_ad_bump',
    'market_post_like_income',
    'animal_conversion_request',
    'animal_conversion_refund'
  ]));

create or replace function private.mm_animal_conversion_request(
  p_animal_player_id text,
  p_request_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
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
  if v_actor is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;
  if v_actor = v_owner then
    raise exception 'owner_conversion_not_allowed' using errcode = '42501';
  end if;
  if p_request_id is null then
    raise exception 'request_id_required' using errcode = '22023';
  end if;
  v_animal_id := pg_catalog.btrim(p_animal_player_id);
  if v_animal_id is null
     or pg_catalog.length(v_animal_id) < 2
     or pg_catalog.length(v_animal_id) > 64
     or v_animal_id ~ '[[:cntrl:]]' then
    raise exception 'invalid_animal_player_id' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(p_request_id::text, 0)
  );

  select * into v_existing
  from private.mm_animal_conversion_requests
  where request_id = p_request_id;

  if found then
    if v_existing.user_id <> v_actor
       or v_existing.animal_player_id <> v_animal_id then
      raise exception 'request_id_conflict' using errcode = '23505';
    end if;
    return pg_catalog.jsonb_build_object(
      'success', true, 'duplicate', true,
      'request_id', v_existing.request_id,
      'status', v_existing.status,
      'balance_reserved', v_existing.balance_reserved,
      'animal_coins_due', v_existing.animal_coins_due
    );
  end if;

  select ids.player_id into v_player_id
  from private.mm_player_ids ids
  where ids.user_id = v_actor;

  if v_player_id is null then
    raise exception 'mm_player_id_missing' using errcode = 'P0002';
  end if;

  select w.balance into v_balance
  from private.mm_wallets w
  where w.user_id = v_actor
  for update;

  if not found then
    raise exception 'wallet_not_found' using errcode = 'P0002';
  end if;
  if v_balance < 25000000 then
    raise exception 'minimum_conversion_balance_required' using errcode = '22003';
  end if;

  -- Reuse the existing server-side 7-day risk model. Its raw score is a penalty;
  -- credibility is the inverse, matching the existing UI's 10 - score calculation.
  v_risk := public.mm_get_public_player_risk_score(v_player_id);
  if coalesce((v_risk->>'success')::boolean, false) is not true
     or coalesce((v_risk->>'player_id'), '') <> v_player_id
     or coalesce((v_risk->>'score')::integer, -1) not between 0 and 10 then
    raise exception 'invalid_risk_review_result' using errcode = 'P0001';
  end if;

  v_risk_score := (v_risk->>'score')::integer;
  v_credibility := 10 - v_risk_score;
  v_animal_coins := pg_catalog.floor(
    (v_balance::numeric * v_credibility::numeric) / 10000
  )::bigint;

  update private.mm_wallets
     set balance = 0,
         updated_at = pg_catalog.clock_timestamp()
   where user_id = v_actor;

  insert into private.mm_store_coin_ledger(
    user_id, delta, entry_type, reference_id, balance_after
  ) values (
    v_actor, -v_balance, 'animal_conversion_request', null, 0
  );

  insert into private.mm_animal_conversion_requests(
    request_id, user_id, mm_player_id, animal_player_id,
    balance_reserved, risk_score, credibility_score, animal_coins_due
  ) values (
    p_request_id, v_actor, v_player_id, v_animal_id,
    v_balance, v_risk_score, v_credibility, v_animal_coins
  );

  return pg_catalog.jsonb_build_object(
    'success', true, 'duplicate', false,
    'request_id', p_request_id,
    'status', 'pending',
    'balance_reserved', v_balance,
    'risk_score', v_risk_score,
    'credibility_score', v_credibility,
    'animal_coins_due', v_animal_coins,
    'balance_after', 0
  );
end;
$function$;

create or replace function private.mm_animal_conversion_list_requests()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_owner constant uuid := 'c15a56c6-844f-4a3d-a667-7b13283a5856';
  v_result jsonb;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;

  if v_actor = v_owner then
    select coalesce(pg_catalog.jsonb_agg(q.item order by q.pending_order, q.created_at desc), '[]'::jsonb)
      into v_result
    from (
      select
        pg_catalog.jsonb_build_object(
          'request_id', r.request_id,
          'mm_player_id', r.mm_player_id,
          'animal_player_id', r.animal_player_id,
          'balance_reserved', r.balance_reserved,
          'risk_score', r.risk_score,
          'credibility_score', r.credibility_score,
          'animal_coins_due', r.animal_coins_due,
          'animal_coins_paid', r.animal_coins_paid,
          'coins_refunded', r.coins_refunded,
          'status', r.status,
          'created_at', r.created_at,
          'admin_action_at', r.admin_action_at
        ) as item,
        r.created_at,
        case when r.status = 'pending' then 0 else 1 end as pending_order
      from private.mm_animal_conversion_requests r
      where r.created_at >= pg_catalog.now() - interval '90 days'
      order by case when r.status = 'pending' then 0 else 1 end, r.created_at desc
      limit 100
    ) q;
  else
    select coalesce(pg_catalog.jsonb_agg(q.item order by q.created_at desc), '[]'::jsonb)
      into v_result
    from (
      select
        pg_catalog.jsonb_build_object(
          'request_id', r.request_id,
          'animal_player_id', r.animal_player_id,
          'status', r.status,
          'created_at', r.created_at,
          'admin_action_at', r.admin_action_at
        ) as item,
        r.created_at
      from private.mm_animal_conversion_requests r
      where r.user_id = v_actor
      order by r.created_at desc
      limit 4
    ) q;
  end if;

  return v_result;
end;
$function$;

create or replace function private.mm_animal_conversion_admin_action(
  p_request_id uuid,
  p_action text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_owner constant uuid := 'c15a56c6-844f-4a3d-a667-7b13283a5856';
  v_request private.mm_animal_conversion_requests%rowtype;
  v_refund bigint := 0;
  v_paid bigint := 0;
  v_balance bigint;
  v_new_balance bigint;
  v_status text;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;
  if v_actor <> v_owner then
    raise exception 'owner_access_denied' using errcode = '42501';
  end if;
  if p_request_id is null
     or p_action not in ('paid','partial','cancelled') then
    raise exception 'invalid_conversion_action' using errcode = '22023';
  end if;

  select * into v_request
  from private.mm_animal_conversion_requests
  where request_id = p_request_id
  for update;

  if not found then
    raise exception 'conversion_request_not_found' using errcode = 'P0002';
  end if;

  if v_request.status <> 'pending' then
    if (p_action = 'paid' and v_request.status = 'paid')
       or (p_action = 'partial' and v_request.status = 'partial')
       or (p_action = 'cancelled' and v_request.status = 'cancelled') then
      return pg_catalog.jsonb_build_object(
        'success', true, 'duplicate', true,
        'request_id', v_request.request_id,
        'status', v_request.status,
        'coins_refunded', v_request.coins_refunded,
        'animal_coins_paid', v_request.animal_coins_paid
      );
    end if;
    raise exception 'conversion_request_not_pending' using errcode = '55000';
  end if;

  if p_action = 'paid' then
    if v_request.animal_coins_due <= 0 then
      raise exception 'zero_animal_payout_cancel_only' using errcode = '22023';
    end if;
    v_status := 'paid';
    v_paid := v_request.animal_coins_due;
  elsif p_action = 'partial' then
    if v_request.animal_coins_due <= 0 then
      raise exception 'zero_animal_payout_cancel_only' using errcode = '22023';
    end if;
    v_status := 'partial';
    v_paid := pg_catalog.floor(v_request.animal_coins_due::numeric / 2)::bigint;
    v_refund := pg_catalog.floor(v_request.balance_reserved::numeric / 2)::bigint;
  else
    v_status := 'cancelled';
    v_refund := v_request.balance_reserved;
  end if;

  if v_refund > 0 then
    insert into private.mm_wallets(user_id) values (v_request.user_id)
    on conflict (user_id) do nothing;

    select w.balance into v_balance
    from private.mm_wallets w
    where w.user_id = v_request.user_id
    for update;

    if v_balance::numeric + v_refund::numeric > 9223372036854775807::numeric then
      raise exception 'balance_overflow' using errcode = '22003';
    end if;

    v_new_balance := (v_balance::numeric + v_refund::numeric)::bigint;

    update private.mm_wallets
       set balance = v_new_balance,
           updated_at = pg_catalog.clock_timestamp()
     where user_id = v_request.user_id;

    insert into private.mm_store_coin_ledger(
      user_id, delta, entry_type, reference_id, balance_after
    ) values (
      v_request.user_id, v_refund, 'animal_conversion_refund', null, v_new_balance
    );
  end if;

  update private.mm_animal_conversion_requests
     set status = v_status,
         animal_coins_paid = v_paid,
         coins_refunded = v_refund,
         admin_user_id = v_actor,
         admin_action_at = pg_catalog.clock_timestamp(),
         updated_at = pg_catalog.clock_timestamp()
   where request_id = p_request_id;

  return pg_catalog.jsonb_build_object(
    'success', true, 'duplicate', false,
    'request_id', p_request_id,
    'status', v_status,
    'coins_refunded', v_refund,
    'animal_coins_paid', v_paid,
    'balance_after', case when v_refund > 0 then v_new_balance else null end
  );
end;
$function$;

revoke all on function private.mm_animal_conversion_request(text,uuid) from public, anon, authenticated;
revoke all on function private.mm_animal_conversion_list_requests() from public, anon, authenticated;
revoke all on function private.mm_animal_conversion_admin_action(uuid,text) from public, anon, authenticated;
grant execute on function private.mm_animal_conversion_request(text,uuid) to postgres;
grant execute on function private.mm_animal_conversion_list_requests() to postgres;
grant execute on function private.mm_animal_conversion_admin_action(uuid,text) to postgres;

create or replace function public.mm_animal_conversion_request(p_animal_player_id text, p_request_id uuid)
returns jsonb language sql security definer set search_path = ''
as $function$ select private.mm_animal_conversion_request(p_animal_player_id,p_request_id); $function$;

create or replace function public.mm_animal_conversion_list_requests()
returns jsonb language sql security definer set search_path = ''
as $function$ select private.mm_animal_conversion_list_requests(); $function$;

create or replace function public.mm_animal_conversion_admin_action(p_request_id uuid, p_action text)
returns jsonb language sql security definer set search_path = ''
as $function$ select private.mm_animal_conversion_admin_action(p_request_id,p_action); $function$;

revoke all on function public.mm_animal_conversion_request(text,uuid) from public, anon;
revoke all on function public.mm_animal_conversion_list_requests() from public, anon;
revoke all on function public.mm_animal_conversion_admin_action(uuid,text) from public, anon;
grant execute on function public.mm_animal_conversion_request(text,uuid) to authenticated;
grant execute on function public.mm_animal_conversion_list_requests() to authenticated;
grant execute on function public.mm_animal_conversion_admin_action(uuid,text) to authenticated;
