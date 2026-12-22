create or replace function private.mm_missions_claim(p_mission_key text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_today date;
  v_start timestamptz;
  v_end timestamptz;
  v_progress integer := 0;
  v_target integer;
  v_reward bigint;
  v_balance bigint;
  v_claim_id bigint;
begin
  if v_uid is null then
    raise exception 'anonymous_session_required' using errcode = '28000';
  end if;

  v_today := (pg_catalog.clock_timestamp() at time zone 'Asia/Tehran')::date;
  v_start := v_today::timestamp at time zone 'Asia/Tehran';
  v_end := (v_today + 1)::timestamp at time zone 'Asia/Tehran';

  case p_mission_key
    when 'click_100' then v_target := 100; v_reward := 300;
    when 'click_500' then v_target := 500; v_reward := 1200;
    when 'click_1000' then v_target := 1000; v_reward := 3000;
    else raise exception 'invalid_mission' using errcode = '22023';
  end case;

  select count(*)::integer into v_progress
  from private.mm_click_request_dedup
  where user_id = v_uid and created_at >= v_start and created_at < v_end;

  if v_progress < v_target then
    raise exception 'mission_not_completed' using errcode = '22023';
  end if;

  insert into private.mm_wallets(user_id) values (v_uid)
  on conflict (user_id) do nothing;

  select balance into v_balance
  from private.mm_wallets where user_id = v_uid for update;

  if v_balance::numeric + v_reward::numeric > 9223372036854775807::numeric then
    raise exception 'wallet_balance_overflow' using errcode = '22003';
  end if;

  insert into private.mm_mission_claims(user_id, mission_date, mission_key, reward)
  values (v_uid, v_today, p_mission_key, v_reward)
  on conflict (user_id, mission_date, mission_key) do nothing
  returning id into v_claim_id;

  if v_claim_id is null then
    raise exception 'mission_already_claimed' using errcode = '23505';
  end if;

  update private.mm_wallets
  set balance = balance + v_reward, updated_at = pg_catalog.clock_timestamp()
  where user_id = v_uid
  returning balance into v_balance;

  insert into private.mm_store_coin_ledger(user_id, delta, entry_type, reference_id, balance_after, created_at)
  values (v_uid, v_reward, 'mission_reward', v_claim_id, v_balance, pg_catalog.clock_timestamp());

  return jsonb_build_object(
    'success', true,
    'mission_key', p_mission_key,
    'reward', v_reward,
    'balance', v_balance
  );
end;
$function$;

create or replace function private.mm_missions_get_state()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_today date;
  v_start timestamptz;
  v_end timestamptz;
  v_clicks integer := 0;
  v_missions jsonb;
begin
  if v_uid is null then
    raise exception 'anonymous_session_required' using errcode = '28000';
  end if;

  v_today := (pg_catalog.clock_timestamp() at time zone 'Asia/Tehran')::date;
  v_start := v_today::timestamp at time zone 'Asia/Tehran';
  v_end := (v_today + 1)::timestamp at time zone 'Asia/Tehran';

  select count(*)::integer into v_clicks
  from private.mm_click_request_dedup
  where user_id = v_uid and created_at >= v_start and created_at < v_end;

  select coalesce(jsonb_agg(jsonb_build_object(
    'key', m.mission_key,
    'title', m.title,
    'description', m.description,
    'target', m.target,
    'reward', m.reward,
    'progress', least(m.target, m.progress),
    'claimed', coalesce(c.id is not null, false),
    'can_claim', (m.progress >= m.target and c.id is null)
  ) order by m.sort_order), '[]'::jsonb)
  into v_missions
  from (
    values
      ('click_100'::text, '۱۰۰ کلیک ثبت کن'::text, 'با کلیک روی سکه، ۱۰۰ کلیک معتبر ثبت کن.'::text, 100::integer, 300::bigint, v_clicks, 1),
      ('click_500'::text, '۵۰۰ کلیک ثبت کن'::text, 'مجموع کلیک‌های معتبر امروزت را به ۵۰۰ برسان.'::text, 500::integer, 1200::bigint, v_clicks, 2),
      ('click_1000'::text, '۱۰۰۰ کلیک ثبت کن'::text, 'امروز ۱۰۰۰ کلیک معتبر ثبت کن.'::text, 1000::integer, 3000::bigint, v_clicks, 3)
  ) as m(mission_key, title, description, target, reward, progress, sort_order)
  left join private.mm_mission_claims c
    on c.user_id = v_uid and c.mission_date = v_today and c.mission_key = m.mission_key;

  return jsonb_build_object(
    'date', v_today,
    'clicks', v_clicks,
    'missions', v_missions
  );
end
$function$;
