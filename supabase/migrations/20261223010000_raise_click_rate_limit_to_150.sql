-- Raise the authoritative rolling click cap to 150 per second.
-- Keep risk-report thresholds proportional to the new cap so legitimate
-- high-rate players are not incorrectly flagged using the old 40/sec ceiling.
do $migration$
declare
  v_definition text;
begin
  v_definition := pg_catalog.pg_get_functiondef('private.mm_register_coin_click_batch(uuid[])'::regprocedure);
  if pg_catalog.strpos(v_definition, 'v_recent_clicks >= 40') = 0
     or pg_catalog.strpos(v_definition, 'least(v_recent_clicks,40)') = 0
     or pg_catalog.strpos(v_definition, '''limit'',40') = 0 then
    raise exception 'Unexpected click-batch function definition; refusing partial rate-limit migration';
  end if;
  v_definition := pg_catalog.replace(v_definition, 'v_recent_clicks >= 40', 'v_recent_clicks >= 150');
  v_definition := pg_catalog.replace(v_definition, 'least(v_recent_clicks,40)', 'least(v_recent_clicks,150)');
  v_definition := pg_catalog.replace(v_definition, '''limit'',40', '''limit'',150');
  execute v_definition;

  v_definition := pg_catalog.pg_get_functiondef('private.mm_owner_get_click_risk_report(text)'::regprocedure);
  if pg_catalog.strpos(v_definition, 'v_max_10s >= 390') = 0
     or pg_catalog.strpos(v_definition, 'v_max_10s >= 360') = 0
     or pg_catalog.strpos(v_definition, 'v_max_60s >= 2300') = 0
     or pg_catalog.strpos(v_definition, 'v_max_60s >= 2100') = 0 then
    raise exception 'Unexpected owner risk-report definition; refusing partial threshold migration';
  end if;
  v_definition := pg_catalog.replace(v_definition, 'v_max_10s >= 390', 'v_max_10s >= 1460');
  v_definition := pg_catalog.replace(v_definition, 'v_max_10s >= 360', 'v_max_10s >= 1350');
  v_definition := pg_catalog.replace(v_definition, 'v_max_60s >= 2300', 'v_max_60s >= 8625');
  v_definition := pg_catalog.replace(v_definition, 'v_max_60s >= 2100', 'v_max_60s >= 7875');
  execute v_definition;

  v_definition := pg_catalog.pg_get_functiondef('public.mm_get_public_player_risk_score(text)'::regprocedure);
  if pg_catalog.strpos(v_definition, 'v_max_10s >= 390') = 0
     or pg_catalog.strpos(v_definition, 'v_max_10s >= 360') = 0
     or pg_catalog.strpos(v_definition, 'v_max_60s >= 2300') = 0
     or pg_catalog.strpos(v_definition, 'v_max_60s >= 2100') = 0 then
    raise exception 'Unexpected public risk-score definition; refusing partial threshold migration';
  end if;
  v_definition := pg_catalog.replace(v_definition, 'v_max_10s >= 390', 'v_max_10s >= 1460');
  v_definition := pg_catalog.replace(v_definition, 'v_max_10s >= 360', 'v_max_10s >= 1350');
  v_definition := pg_catalog.replace(v_definition, 'v_max_60s >= 2300', 'v_max_60s >= 8625');
  v_definition := pg_catalog.replace(v_definition, 'v_max_60s >= 2100', 'v_max_60s >= 7875');
  execute v_definition;
end;
$migration$;
