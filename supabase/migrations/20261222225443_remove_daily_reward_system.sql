drop function if exists public.mm_store_claim_daily();
drop function if exists private.mm_store_claim_daily();

create or replace function private.mm_store_get_state()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_balance bigint;
begin
  if v_uid is null then
    raise exception 'anonymous_session_required' using errcode = '28000';
  end if;

  update private.mm_gift_codes
  set budget_remaining = 0
  where creator_user_id = v_uid
    and expires_at <= pg_catalog.clock_timestamp()
    and budget_remaining > 0;

  select balance into v_balance
  from private.mm_wallets
  where user_id = v_uid;

  return jsonb_build_object('balance', coalesce(v_balance, 0));
end
$function$;

alter table private.mm_store_settings
  drop column if exists daily_reward,
  drop column if exists daily_rewards;
