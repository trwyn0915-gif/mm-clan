-- Owner-only, read-only click risk report.
-- This migration does not alter wallets, player progress, click acceptance,
-- rate limits, or automatic penalties.

create or replace function private.mm_owner_get_click_risk_report(p_player_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_owner constant uuid := 'c15a56c6-844f-4a3d-a667-7b13283a5856';
  v_user_id uuid;
  v_player_id text;
  v_balance bigint;
  v_incoming bigint := 0;
  v_accepted bigint := 0;
  v_rejected bigint := 0;
  v_duplicates bigint := 0;
  v_batches bigint := 0;
  v_max_10s integer := 0;
  v_max_60s integer := 0;
  v_saturated_minutes bigint := 0;
  v_rate_events bigint := 0;
  v_duplicate_events bigint := 0;
  v_reject_ratio numeric := 0;
  v_duplicate_ratio numeric := 0;
  v_score integer := 0;
  v_reasons jsonb := '[]'::jsonb;
  v_now timestamptz := pg_catalog.clock_timestamp();
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;
  if v_actor <> v_owner then
    raise exception 'owner_access_denied' using errcode = '42501';
  end if;
  if p_player_id is null
     or length(pg_catalog.btrim(p_player_id)) < 5
     or length(pg_catalog.btrim(p_player_id)) > 64 then
    raise exception 'invalid_player_id' using errcode = '22023';
  end if;

  select ids.user_id, ids.player_id
    into v_user_id, v_player_id
  from private.mm_player_ids ids
  where ids.player_id = pg_catalog.upper(pg_catalog.btrim(p_player_id));

  if v_user_id is null then
    raise exception 'player_not_found' using errcode = 'P0002';
  end if;

  select w.balance into v_balance
  from private.mm_wallets w
  where w.user_id = v_user_id;

  select
    coalesce(sum(a.incoming_count),0),
    coalesce(sum(a.accepted_count),0),
    coalesce(sum(a.rejected_count),0),
    coalesce(sum(a.duplicate_count),0),
    coalesce(sum(a.batch_count),0),
    coalesce(max(a.max_clicks_in_10s),0),
    coalesce(max(a.max_clicks_in_60s),0),
    count(*) filter (where a.max_clicks_in_10s >= 360)
  into v_incoming,v_accepted,v_rejected,v_duplicates,v_batches,
       v_max_10s,v_max_60s,v_saturated_minutes
  from private.mm_click_activity_minute a
  where a.user_id = v_user_id
    and a.minute_at >= v_now - interval '24 hours';

  select
    count(*) filter (where e.event_type='click_rate_limited'),
    count(*) filter (where e.event_type='duplicate_click_request')
  into v_rate_events,v_duplicate_events
  from private.mm_security_events e
  where e.user_id = v_user_id
    and e.created_at >= v_now - interval '24 hours';

  v_reject_ratio := case when v_incoming > 0 then v_rejected::numeric / v_incoming else 0 end;
  v_duplicate_ratio := case when v_incoming > 0 then v_duplicates::numeric / v_incoming else 0 end;

  if v_max_10s >= 390 then
    v_score := v_score + 25;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','near_rate_ceiling_10s','points',25,'detail','نزدیک سقف سروری در بازه ۱۰ ثانیه'));
  elsif v_max_10s >= 360 then
    v_score := v_score + 15;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','high_rate_10s','points',15,'detail','نرخ بالای ثبت کلیک در بازه ۱۰ ثانیه'));
  end if;

  if v_max_60s >= 2300 then
    v_score := v_score + 25;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','near_rate_ceiling_60s','points',25,'detail','نزدیک سقف سروری در بازه ۶۰ ثانیه'));
  elsif v_max_60s >= 2100 then
    v_score := v_score + 15;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','high_rate_60s','points',15,'detail','نرخ بالای ثبت کلیک در بازه ۶۰ ثانیه'));
  end if;

  if v_rejected >= 50 and v_reject_ratio >= 0.25 then
    v_score := v_score + 25;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','high_rejection_ratio','points',25,'detail','نسبت بالای درخواست‌های ردشده'));
  elsif v_rejected >= 50 and v_reject_ratio >= 0.10 then
    v_score := v_score + 15;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','elevated_rejection_ratio','points',15,'detail','نسبت قابل توجه درخواست‌های ردشده'));
  end if;

  if v_duplicates >= 50 and v_duplicate_ratio >= 0.20 then
    v_score := v_score + 20;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','high_duplicate_ratio','points',20,'detail','تکرار زیاد شناسه درخواست‌ها'));
  elsif v_duplicates >= 50 and v_duplicate_ratio >= 0.05 then
    v_score := v_score + 10;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','elevated_duplicate_ratio','points',10,'detail','تکرار قابل توجه شناسه درخواست‌ها'));
  end if;

  if v_rate_events >= 30 then
    v_score := v_score + 20;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','repeated_rate_limits','points',20,'detail','تعداد زیاد رویداد محدودیت نرخ'));
  elsif v_rate_events >= 10 then
    v_score := v_score + 10;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','rate_limits','points',10,'detail','تکرار رویداد محدودیت نرخ'));
  end if;

  if v_saturated_minutes >= 3 then
    v_score := v_score + 15;
    v_reasons := v_reasons || jsonb_build_array(jsonb_build_object('code','repeated_peak_minutes','points',15,'detail','ثبت اوج نرخ در چند دقیقه جداگانه'));
  end if;

  v_score := least(v_score,100);

  return pg_catalog.jsonb_build_object(
    'success',true,
    'player_id',v_player_id,
    'balance',coalesce(v_balance,0),
    'window_hours',24,
    'risk_score',v_score,
    'risk_level',case when v_score >= 60 then 'high' when v_score >= 30 then 'review' else 'low' end,
    'automatic_action',false,
    'metrics',pg_catalog.jsonb_build_object(
      'batches',v_batches,
      'incoming_requests',v_incoming,
      'accepted_requests',v_accepted,
      'rejected_requests',v_rejected,
      'rejected_ratio',round(v_reject_ratio,4),
      'duplicate_requests',v_duplicates,
      'duplicate_ratio',round(v_duplicate_ratio,4),
      'rate_limit_events',v_rate_events,
      'duplicate_event_records',v_duplicate_events,
      'peak_10s',v_max_10s,
      'peak_60s',v_max_60s,
      'peak_minutes',v_saturated_minutes
    ),
    'reasons',v_reasons,
    'generated_at',v_now
  );
end;
$function$;

revoke all on function private.mm_owner_get_click_risk_report(text) from public, anon, authenticated;
grant execute on function private.mm_owner_get_click_risk_report(text) to authenticated;

create or replace function public.mm_owner_get_click_risk_report(p_player_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select private.mm_owner_get_click_risk_report(p_player_id);
$function$;

revoke all on function public.mm_owner_get_click_risk_report(text) from public, anon;
grant execute on function public.mm_owner_get_click_risk_report(text) to authenticated;
