create or replace function private.mm_buy_upgrade_with_clicks_idempotent(
  p_purchase_request_id uuid,
  p_upgrade_key text,
  p_request_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_total integer := coalesce(cardinality(p_request_ids), 0);
  v_offset integer;
  v_chunk uuid[];
  v_click_result jsonb;
  v_state jsonb;
  v_accepted integer := 0;
  v_rejected integer := 0;
  v_rejected_ids uuid[] := '{}'::uuid[];
  v_chunk_rejected uuid[];
  v_existing_upgrade_key text;
  v_existing_request_ids uuid[];
  v_existing_response jsonb;
  v_audit_before bigint;
  v_audit_id bigint;
  v_response jsonb;
  v_blocked boolean := false;
begin
  if v_user_id is null then
    raise exception 'anonymous_session_required' using errcode = '28000';
  end if;
  if p_purchase_request_id is null then
    raise exception 'purchase_request_id_required' using errcode = '22023';
  end if;
  if p_request_ids is null then
    raise exception 'request_ids_required' using errcode = '22023';
  end if;
  if v_total > 1000 then
    raise exception 'purchase_click_queue_too_large' using errcode = '22023';
  end if;
  if array_position(p_request_ids, null) is not null then
    raise exception 'request_id_required' using errcode = '22023';
  end if;

  insert into private.mm_wallets(user_id)
  values (v_user_id)
  on conflict (user_id) do nothing;

  perform 1
  from private.mm_wallets
  where user_id = v_user_id
  for update;

  select upgrade_key, request_ids, response
    into v_existing_upgrade_key, v_existing_request_ids, v_existing_response
  from private.mm_upgrade_purchase_audit
  where user_id = v_user_id
    and request_id = p_purchase_request_id
  for update;

  if found then
    if v_existing_upgrade_key is distinct from p_upgrade_key
       or v_existing_request_ids is distinct from p_request_ids then
      raise exception 'purchase_request_id_conflict' using errcode = '23505';
    end if;
    if v_existing_response is null then
      raise exception 'purchase_request_result_unavailable' using errcode = '55000';
    end if;
    v_existing_response := pg_catalog.jsonb_set(
      v_existing_response,
      '{upgrade_state}',
      private.mm_get_upgrade_state(),
      true
    );
    return v_existing_response;
  end if;

  if v_total > 0 then
    for v_offset in 1..v_total by 100 loop
      v_chunk := p_request_ids[v_offset:least(v_offset + 99, v_total)];

      if v_blocked then
        v_rejected := v_rejected + cardinality(v_chunk);
        v_rejected_ids := v_rejected_ids || v_chunk;
        continue;
      end if;

      -- Use the public anti-cheat wrapper so an upgrade cannot bypass an
      -- active click penalty while committing its pending click queue.
      v_click_result := public.mm_register_coin_click_batch(v_chunk);

      if coalesce((v_click_result->>'blocked')::boolean, false) then
        v_blocked := true;
        v_rejected := v_rejected + cardinality(v_chunk);
        v_rejected_ids := v_rejected_ids || v_chunk;
        continue;
      end if;

      v_accepted := v_accepted + coalesce((v_click_result->>'accepted_count')::integer, 0);
      v_rejected := v_rejected + coalesce((v_click_result->>'rejected_count')::integer, 0);

      select coalesce(array_agg(value::uuid), '{}'::uuid[])
        into v_chunk_rejected
      from pg_catalog.jsonb_array_elements_text(
        coalesce(v_click_result->'rejected_request_ids', '[]'::jsonb)
      ) as x(value);
      v_rejected_ids := v_rejected_ids || v_chunk_rejected;
    end loop;
  end if;

  v_audit_before := coalesce((
    select max(id)
    from private.mm_upgrade_purchase_audit
    where user_id = v_user_id
  ), 0);

  v_state := private.mm_buy_upgrade(p_upgrade_key);

  v_response := pg_catalog.jsonb_build_object(
    'upgrade_state', v_state,
    'accepted_count', v_accepted,
    'rejected_count', v_rejected,
    'rejected_request_ids', pg_catalog.to_jsonb(v_rejected_ids)
  );

  select id
    into v_audit_id
  from private.mm_upgrade_purchase_audit
  where user_id = v_user_id
    and id > v_audit_before
  order by id desc
  limit 1
  for update;

  if v_audit_id is null then
    raise exception 'upgrade_purchase_audit_missing' using errcode = '55000';
  end if;

  update private.mm_upgrade_purchase_audit
  set request_id = p_purchase_request_id,
      request_ids = p_request_ids,
      response = v_response
  where id = v_audit_id
    and user_id = v_user_id;

  return v_response;
end;
$function$;

revoke all on function public.mm_buy_upgrade(text) from public, anon, authenticated;
revoke all on function public.mm_buy_upgrade_with_clicks(text,uuid[]) from public, anon, authenticated;
revoke all on function private.mm_buy_upgrade(text) from public, anon, authenticated;
revoke all on function private.mm_buy_upgrade_with_clicks(text,uuid[]) from public, anon, authenticated;
revoke all on function private.mm_buy_upgrade_with_clicks_idempotent(uuid,text,uuid[]) from public, anon, authenticated;
revoke all on function public.mm_buy_upgrade_with_clicks_idempotent(uuid,text,uuid[]) from public, anon, authenticated;
grant execute on function public.mm_buy_upgrade_with_clicks_idempotent(uuid,text,uuid[]) to authenticated;
