-- Align persistence evidence with the 150-click/second server ceiling.
-- The old 360-per-10-second marker caused ordinary fast players to accrue
-- "peak minutes" even though the actual risk thresholds had already moved.
do $migration$
declare
  v_definition text;
begin
  v_definition := pg_catalog.pg_get_functiondef('private.mm_owner_get_click_risk_report(text)'::regprocedure);
  if pg_catalog.strpos(v_definition, 'count(*) filter (where a.max_clicks_in_10s >= 360)') = 0 then
    raise exception 'Unexpected owner risk-report definition; refusing partial threshold migration';
  end if;
  v_definition := pg_catalog.replace(
    v_definition,
    'count(*) filter (where a.max_clicks_in_10s >= 360)',
    'count(*) filter (where a.max_clicks_in_10s >= 1350)'
  );
  execute v_definition;

  v_definition := pg_catalog.pg_get_functiondef('public.mm_get_public_player_risk_score(text)'::regprocedure);
  if pg_catalog.strpos(v_definition, 'count(*) filter(where a.max_clicks_in_10s >= 360)') = 0 then
    raise exception 'Unexpected public risk-score definition; refusing partial threshold migration';
  end if;
  v_definition := pg_catalog.replace(
    v_definition,
    'count(*) filter(where a.max_clicks_in_10s >= 360)',
    'count(*) filter(where a.max_clicks_in_10s >= 1350)'
  );
  execute v_definition;
end;
$migration$;
