-- Reject NULL admin actions explicitly; SQL three-valued logic must never
-- allow a NULL action to fall through to the cancellation branch.
create or replace function private.mm_animal_conversion_admin_action(
  p_request_id uuid,
  p_action text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_owner constant uuid := 'c15a56c6-844f-4a3d-a667-7b13283a5856';
  v_request private.mm_animal_conversion_requests%rowtype;
  v_refund bigint := 0;
  v_paid bigint := 0;
  v_balance bigint;
  v_new_balance bigint;
  v_status text;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;
  if v_actor <> v_owner then
    raise exception 'owner_access_denied' using errcode = '42501';
  end if;
  if p_request_id is null
     or p_action is null
     or p_action not in ('paid','partial','cancelled') then
    raise exception 'invalid_conversion_action' using errcode = '22023';
  end if;

  select * into v_request
  from private.mm_animal_conversion_requests
  where request_id = p_request_id
  for update;

  if not found then
    raise exception 'conversion_request_not_found' using errcode = 'P0002';
  end if;

  if v_request.status <> 'pending' then
    if (p_action = 'paid' and v_request.status = 'paid')
       or (p_action = 'partial' and v_request.status = 'partial')
       or (p_action = 'cancelled' and v_request.status = 'cancelled') then
      return pg_catalog.jsonb_build_object(
        'success', true, 'duplicate', true,
        'request_id', v_request.request_id,
        'status', v_request.status,
        'coins_refunded', v_request.coins_refunded,
        'animal_coins_paid', v_request.animal_coins_paid
      );
    end if;
    raise exception 'conversion_request_not_pending' using errcode = '55000';
  end if;

  if p_action = 'paid' then
    if v_request.animal_coins_due <= 0 then
      raise exception 'zero_animal_payout_cancel_only' using errcode = '22023';
    end if;
    v_status := 'paid';
    v_paid := v_request.animal_coins_due;
  elsif p_action = 'partial' then
    if v_request.animal_coins_due <= 0 then
      raise exception 'zero_animal_payout_cancel_only' using errcode = '22023';
    end if;
    v_status := 'partial';
    v_paid := pg_catalog.floor(v_request.animal_coins_due::numeric / 2)::bigint;
    if v_paid <= 0 then
      raise exception 'partial_animal_payout_would_be_zero' using errcode = '22023';
    end if;
    v_refund := pg_catalog.floor(v_request.balance_reserved::numeric / 2)::bigint;
  else
    v_status := 'cancelled';
    v_refund := v_request.balance_reserved;
  end if;

  if v_refund > 0 then
    insert into private.mm_wallets(user_id) values (v_request.user_id)
    on conflict (user_id) do nothing;

    select w.balance into v_balance
    from private.mm_wallets w
    where w.user_id = v_request.user_id
    for update;

    if v_balance::numeric + v_refund::numeric > 9223372036854775807::numeric then
      raise exception 'balance_overflow' using errcode = '22003';
    end if;

    v_new_balance := (v_balance::numeric + v_refund::numeric)::bigint;

    update private.mm_wallets
       set balance = v_new_balance,
           updated_at = pg_catalog.clock_timestamp()
     where user_id = v_request.user_id;

    insert into private.mm_store_coin_ledger(
      user_id, delta, entry_type, reference_id, balance_after
    ) values (
      v_request.user_id, v_refund, 'animal_conversion_refund', null, v_new_balance
    );
  end if;

  update private.mm_animal_conversion_requests
     set status = v_status,
         animal_coins_paid = v_paid,
         coins_refunded = v_refund,
         admin_user_id = v_actor,
         admin_action_at = pg_catalog.clock_timestamp(),
         updated_at = pg_catalog.clock_timestamp()
   where request_id = p_request_id;

  return pg_catalog.jsonb_build_object(
    'success', true,
    'duplicate', false,
    'request_id', p_request_id,
    'status', v_status,
    'coins_refunded', v_refund,
    'animal_coins_paid', v_paid,
    'balance_after', case when v_refund > 0 then v_new_balance else null end
  );
end;
$function$;
