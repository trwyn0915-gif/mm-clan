alter table private.mm_bug_reports
  drop constraint if exists mm_bug_reports_message_length;

alter table private.mm_bug_reports
  add constraint mm_bug_reports_message_length
  check (
    pg_catalog.char_length(
      pg_catalog.regexp_replace(
        pg_catalog.translate(
          message,
          pg_catalog.chr(8203) || pg_catalog.chr(65279) || pg_catalog.chr(8288) || pg_catalog.chr(173),
          ''
        ),
        '^[[:space:]]+|[[:space:]]+$',
        '',
        'g'
      )
    ) between 10 and 1500
  );

create or replace function public.mm_submit_bug_report(p_message text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_player_id text;
  v_message text := pg_catalog.regexp_replace(
    pg_catalog.translate(
      coalesce(p_message, ''),
      pg_catalog.chr(8203) || pg_catalog.chr(65279) || pg_catalog.chr(8288) || pg_catalog.chr(173),
      ''
    ),
    '^[[:space:]]+|[[:space:]]+$',
    '',
    'g'
  );
  v_recent_count integer;
  v_report_id uuid;
  v_created_at timestamptz;
begin
  if v_user_id is null then
    raise exception using errcode = '28000', message = 'authentication_required';
  end if;

  if pg_catalog.char_length(v_message) < 10 or pg_catalog.char_length(v_message) > 1500 then
    raise exception using errcode = '22023', message = 'invalid_report_length';
  end if;

  select ids.player_id
    into v_player_id
    from private.mm_player_ids as ids
   where ids.user_id = v_user_id;

  if not found or v_player_id is null or pg_catalog.btrim(v_player_id) = '' then
    raise exception using errcode = 'P0002', message = 'player_identity_unavailable';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_user_id::text, 74201931)
  );

  select pg_catalog.count(*)
    into v_recent_count
    from private.mm_bug_reports as reports
   where reports.user_id = v_user_id
     and reports.created_at >= pg_catalog.clock_timestamp() - interval '10 minutes';

  if v_recent_count >= 3 then
    raise exception using errcode = 'P0001', message = 'report_rate_limited';
  end if;

  insert into private.mm_bug_reports (user_id, player_id, message)
  values (v_user_id, v_player_id, v_message)
  returning id, created_at into v_report_id, v_created_at;

  return pg_catalog.jsonb_build_object(
    'success', true,
    'report_id', v_report_id,
    'created_at', v_created_at
  );
end;
$function$;

revoke all on function public.mm_submit_bug_report(text) from public, anon, authenticated;
grant execute on function public.mm_submit_bug_report(text) to authenticated;
