create or replace function public.mm_get_public_player_risk_score(p_player_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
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
  if v_actor is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;

  if p_player_id is null
     or pg_catalog.length(pg_catalog.btrim(p_player_id)) < 5
     or pg_catalog.length(pg_catalog.btrim(p_player_id)) > 64
     or pg_catalog.upper(pg_catalog.btrim(p_player_id)) !~ '^MM_[A-Z0-9_]{4,60}$' then
    raise exception 'invalid_player_id' using errcode = '22023';
  end if;

  insert into private.mm_public_risk_review_limits(actor_user_id,window_started_at,request_count)
  values(v_actor,v_now,1)
  on conflict(actor_user_id) do update
    set window_started_at = case
          when private.mm_public_risk_review_limits.window_started_at <= v_now - interval '1 minute' then v_now
          else private.mm_public_risk_review_limits.window_started_at
        end,
        request_count = case
          when private.mm_public_risk_review_limits.window_started_at <= v_now - interval '1 minute' then 1
          else private.mm_public_risk_review_limits.request_count + 1
        end
  returning request_count into v_count;

  if v_count > 8 then
    raise exception 'review_rate_limited' using errcode = 'P0001';
  end if;

  select ids.user_id,ids.player_id
    into v_user_id,v_player_id
  from private.mm_player_ids ids
  where ids.player_id=pg_catalog.upper(pg_catalog.btrim(p_player_id));

  if v_user_id is null then
    raise exception 'player_not_found' using errcode = 'P0002';
  end if;

  select coalesce((select w.balance from private.mm_wallets w where w.user_id=v_user_id),0)
    into v_balance;

  select
    coalesce(sum(a.incoming_count),0),
    coalesce(sum(a.rejected_count),0),
    coalesce(sum(a.duplicate_count),0),
    coalesce(sum(a.rate_limited_batches),0),
    coalesce(max(a.max_clicks_in_10s),0),
    coalesce(max(a.max_clicks_in_60s),0),
    count(*) filter(where a.max_clicks_in_10s >= 1350)
  into v_incoming,v_rejected,v_duplicates,v_rate_limited_batches,
       v_max_10s,v_max_60s,v_peak_minutes
  from private.mm_click_activity_minute a
  where a.user_id=v_user_id and a.minute_at >= v_now - interval '7 days';

  select
    count(*) filter(where e.event_type='click_rate_limited'),
    count(*) filter(where e.event_type='duplicate_click_request')
  into v_rate_events,v_duplicate_events
  from private.mm_security_events e
  where e.user_id=v_user_id and e.created_at >= v_now - interval '7 days';

  v_rate_events := greatest(v_rate_events,v_rate_limited_batches);
  v_duplicates := greatest(v_duplicates,v_duplicate_events);
  v_reject_ratio := case when v_incoming > 0 then v_rejected::numeric/v_incoming else 0 end;
  v_duplicate_ratio := case when v_incoming > 0 then v_duplicates::numeric/v_incoming else 0 end;

  if v_max_10s >= 1460 then v_raw_score:=v_raw_score+25;
  elsif v_max_10s >= 1350 then v_raw_score:=v_raw_score+15; end if;

  if v_max_60s >= 8625 then v_raw_score:=v_raw_score+25;
  elsif v_max_60s >= 7875 then v_raw_score:=v_raw_score+15; end if;

  if v_rejected >= 50 and v_reject_ratio >= 0.25 then v_raw_score:=v_raw_score+25;
  elsif v_rejected >= 50 and v_reject_ratio >= 0.10 then v_raw_score:=v_raw_score+15; end if;

  if v_duplicates >= 50 and v_duplicate_ratio >= 0.20 then v_raw_score:=v_raw_score+20;
  elsif v_duplicates >= 50 and v_duplicate_ratio >= 0.05 then v_raw_score:=v_raw_score+10; end if;

  if v_rate_events >= 30 then v_raw_score:=v_raw_score+20;
  elsif v_rate_events >= 10 then v_raw_score:=v_raw_score+10; end if;

  if v_peak_minutes >= 3 then v_raw_score:=v_raw_score+15; end if;

  v_public_score := least(10,pg_catalog.ceil(least(v_raw_score,100)::numeric/10)::integer);
  v_evidence_insufficient := v_incoming < 100 and v_public_score < 2;
  if v_evidence_insufficient then
    v_public_score := 2;
  end if;

  return pg_catalog.jsonb_build_object(
    'success',true,
    'player_id',v_player_id,
    'score',v_public_score,
    'coins',v_balance::text,
    'evidence_status',case when v_evidence_insufficient then 'insufficient' else 'available' end,
    'level',case when v_public_score >= 8 then 'high'
                 when v_public_score >= 4 then 'medium'
                 else 'low' end,
    'window_hours',168
  );
end;
$function$;

revoke all on function public.mm_get_public_player_risk_score(text) from public, anon;
grant execute on function public.mm_get_public_player_risk_score(text) to authenticated;
