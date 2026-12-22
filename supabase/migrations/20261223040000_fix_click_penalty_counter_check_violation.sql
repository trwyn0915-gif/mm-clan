-- Keep the counter-check fix while preserving the global wallet -> penalty -> progress lock order.
-- Earlier versions of this wrapper locked the penalty row before the wallet row,
-- which could deadlock against upgrade purchases that already hold the wallet row.
do $migration$
declare
  v_definition text;
  v_old_block text := E'  insert into private.mm_click_penalties(user_id)\n  values (v_user_id)\n  on conflict (user_id) do nothing;\n\n  select consecutive_violations, blocked_until\n    into v_violations, v_blocked_until\n  from private.mm_click_penalties\n  where user_id = v_user_id\n  for update;';
  v_new_block text := E'  -- Global mutation lock order: wallet first, then penalty, then progress.\n  insert into private.mm_wallets(user_id)\n  values (v_user_id)\n  on conflict (user_id) do nothing;\n\n  perform 1\n  from private.mm_wallets\n  where user_id = v_user_id\n  for update;\n\n  insert into private.mm_click_penalties(user_id)\n  values (v_user_id)\n  on conflict (user_id) do nothing;\n\n  select consecutive_violations, blocked_until\n    into v_violations, v_blocked_until\n  from private.mm_click_penalties\n  where user_id = v_user_id\n  for update;';
begin
  v_definition := pg_catalog.pg_get_functiondef('public.mm_register_coin_click_batch(uuid[])'::regprocedure);
  if pg_catalog.strpos(v_definition, 'perform 1') > 0
     and pg_catalog.strpos(v_definition, 'from private.mm_wallets') > 0
     and pg_catalog.strpos(v_definition, 'from private.mm_wallets') < pg_catalog.strpos(v_definition, 'from private.mm_click_penalties') then
    null; -- Already locks wallet before penalty.
  elsif pg_catalog.strpos(v_definition, v_old_block) > 0 then
    v_definition := pg_catalog.replace(v_definition, v_old_block, v_new_block);
    execute v_definition;
  else
    raise exception 'Unexpected click wrapper definition; refusing unsafe replacement';
  end if;
end;
$migration$;
