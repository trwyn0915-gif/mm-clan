create or replace function public.mm_register_coin_click_batch(p_request_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_blocked_until timestamptz;
  v_violations smallint := 0;
  v_recent_rejected_clicks integer := 0;
  v_balance bigint := 0;
  v_result jsonb;
  v_remaining integer := 0;
begin
  if v_user_id is null then
    raise exception 'anonymous_session_required' using errcode = '28000';
  end if;
  if p_request_ids is null or cardinality(p_request_ids) < 1 or cardinality(p_request_ids) > 100 then
    raise exception 'invalid_click_batch_size' using errcode = '22023';
  end if;
  if array_position(p_request_ids, null) is not null then
    raise exception 'request_id_required' using errcode = '22023';
  end if;

  -- All wallet-changing paths lock the wallet before penalty and progress rows.
  -- The upgrade purchase path already owns this wallet lock before calling this
  -- wrapper; acquiring it here first gives standalone click batches the same order.
  insert into private.mm_wallets(user_id)
  values (v_user_id)
  on conflict (user_id) do nothing;

  perform 1
  from private.mm_wallets
  where user_id = v_user_id
  for update;

  insert into private.mm_click_penalties(user_id)
  values (v_user_id)
  on conflict (user_id) do nothing;

  select consecutive_violations, blocked_until
    into v_violations, v_blocked_until
  from private.mm_click_penalties
  where user_id = v_user_id
  for update;

  v_now := pg_catalog.clock_timestamp();

  if v_blocked_until is not null and v_blocked_until > v_now then
    select balance into v_balance
    from private.mm_wallets
    where user_id = v_user_id;

    v_remaining := greatest(0, ceil(extract(epoch from (v_blocked_until - v_now)))::integer);
    return jsonb_build_object(
      'accepted_count', 0,
      'rejected_count', cardinality(p_request_ids),
      'rejected_request_ids', '[]'::jsonb,
      'balance', coalesce(v_balance, 0),
      'reward_per_click', 1,
      'blocked', true,
      'blocked_until', v_blocked_until,
      'remaining_seconds', v_remaining,
      'consecutive_violations', coalesce(v_violations, 0)
    );
  end if;

  v_result := private.mm_register_coin_click_batch(p_request_ids);

  select coalesce(sum(
    case
      when details->>'rejected_count' ~ '^[0-9]{1,6}$'
        then (details->>'rejected_count')::integer
      else 0
    end
  ), 0)::integer
    into v_recent_rejected_clicks
  from private.mm_security_events
  where user_id = v_user_id
    and event_type = 'click_rate_limited'
    and created_at > v_now - interval '60 seconds';

  -- Keep the display counter within its 0..3 constraint; use the full
  -- rolling rejected count for the actual anti-abuse block decision.
  v_violations := least(3, greatest(0, v_recent_rejected_clicks))::smallint;

  if v_recent_rejected_clicks >= 100 then
    v_blocked_until := pg_catalog.clock_timestamp() + interval '5 hours';
    v_violations := 3;
  else
    v_blocked_until := null;
  end if;

  update private.mm_click_penalties
  set consecutive_violations = v_violations,
      blocked_until = v_blocked_until,
      updated_at = pg_catalog.clock_timestamp()
  where user_id = v_user_id;

  if v_blocked_until is not null then
    v_remaining := greatest(0, ceil(extract(epoch from (v_blocked_until - pg_catalog.clock_timestamp())))::integer);
  else
    v_remaining := 0;
  end if;

  return v_result || jsonb_build_object(
    'blocked', v_remaining > 0,
    'blocked_until', v_blocked_until,
    'remaining_seconds', v_remaining,
    'consecutive_violations', v_violations
  );
end;
$function$;
