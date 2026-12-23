-- Charge 5,000,000 coins for every ad edit.
-- The wallet debit, ad update, ledger row, and idempotency record are one transaction.

alter table private.mm_market_transactions
  drop constraint if exists mm_market_transactions_action_check;
alter table private.mm_market_transactions
  add constraint mm_market_transactions_action_check
  check (action = any (array['publish','edit','bump','restore']));

alter table private.mm_store_coin_ledger
  drop constraint if exists mm_store_coin_ledger_entry_type_check;
alter table private.mm_store_coin_ledger
  add constraint mm_store_coin_ledger_entry_type_check
  check (entry_type = any (array[
    'daily_reward','gift_code_create','gift_code_redeem','gift_code_expired_burn',
    'admin_credit','owner_adjustment','owner_player_zero',
    'market_ad_publish','market_ad_edit','market_ad_bump'
  ]));

drop function if exists public.mm_market_update_ad(bigint,text,text,text,text);
drop function if exists private.mm_market_update_ad(bigint,text,text,text,text);

create function private.mm_market_update_ad(
  p_ad_id bigint,
  p_description text,
  p_image_path text,
  p_channel_url text,
  p_group_url text,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_balance bigint;
  v_new_balance bigint;
  v_old_path text;
  v_existing private.mm_market_transactions%rowtype;
  v_fingerprint text;
  v_fee bigint := 5000000;
begin
  if v_uid is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;
  if p_request_id is null then
    raise exception 'request_id_required' using errcode = '22023';
  end if;
  if p_description is null
     or pg_catalog.char_length(pg_catalog.btrim(p_description)) < 1
     or pg_catalog.char_length(pg_catalog.btrim(p_description)) > 1500 then
    raise exception 'invalid_market_description' using errcode = '22023';
  end if;
  if p_image_path is null
     or p_image_path not like v_uid::text || '/%'
     or not exists (
       select 1 from storage.objects o
       where o.bucket_id = 'mm-market-images'
         and o.name = p_image_path
     ) then
    raise exception 'invalid_market_image' using errcode = '22023';
  end if;
  if not private.mm_market_valid_channel_url(p_channel_url) then
    raise exception 'invalid_market_channel_url' using errcode = '22023';
  end if;
  if not private.mm_market_valid_group_url(p_group_url) then
    raise exception 'invalid_market_group_url' using errcode = '22023';
  end if;

  v_fingerprint := pg_catalog.md5(
    pg_catalog.jsonb_build_array(
      'edit',
      p_ad_id,
      pg_catalog.btrim(p_description),
      p_image_path,
      p_channel_url,
      p_group_url
    )::text
  );

  insert into private.mm_wallets(user_id)
  values (v_uid)
  on conflict (user_id) do nothing;

  select balance
  into v_balance
  from private.mm_wallets
  where user_id = v_uid
  for update;

  select *
  into v_existing
  from private.mm_market_transactions
  where user_id = v_uid
    and request_id = p_request_id;

  if found then
    if v_existing.request_fingerprint <> v_fingerprint then
      raise exception 'request_id_conflict' using errcode = '22023';
    end if;
    return pg_catalog.jsonb_build_object(
      'success', true,
      'replayed', true,
      'action', 'edit',
      'ad_id', v_existing.ad_id,
      'balance', v_existing.balance_after,
      'cost', v_existing.amount
    );
  end if;

  select image_path
  into v_old_path
  from private.mm_market_ads
  where id = p_ad_id
    and owner_user_id = v_uid
    and (
      status = 'active'
      or (
        status = 'expired'
        and expires_at + interval '7 days' > v_now
      )
    )
  for update;

  if not found then
    raise exception 'market_ad_not_found' using errcode = 'P0002';
  end if;

  if v_balance < v_fee then
    raise exception 'insufficient_coins' using errcode = '22003';
  end if;

  update private.mm_market_ads
  set description = pg_catalog.btrim(p_description),
      image_path = p_image_path,
      channel_url = p_channel_url,
      group_url = p_group_url,
      updated_at = v_now
  where id = p_ad_id
    and owner_user_id = v_uid;

  if v_old_path is distinct from p_image_path then
    insert into private.mm_market_image_cleanup(object_path, user_id)
    values (v_old_path, v_uid)
    on conflict (object_path) do nothing;
  end if;

  update private.mm_wallets
  set balance = balance - v_fee,
      updated_at = v_now
  where user_id = v_uid
  returning balance into v_new_balance;

  insert into private.mm_store_coin_ledger(
    user_id, delta, entry_type, reference_id, balance_after, created_at
  )
  values (
    v_uid, -v_fee, 'market_ad_edit', p_ad_id, v_new_balance, v_now
  );

  insert into private.mm_market_transactions(
    user_id, request_id, request_fingerprint, action,
    ad_id, amount, balance_after, created_at
  )
  values (
    v_uid, p_request_id, v_fingerprint, 'edit',
    p_ad_id, v_fee, v_new_balance, v_now
  );

  return pg_catalog.jsonb_build_object(
    'success', true,
    'replayed', false,
    'action', 'edit',
    'ad_id', p_ad_id,
    'balance', v_new_balance,
    'cost', v_fee
  );
end
$function$;

revoke all on function private.mm_market_update_ad(bigint,text,text,text,text,uuid)
  from public, anon, authenticated;
grant execute on function private.mm_market_update_ad(bigint,text,text,text,text,uuid)
  to authenticated;

create function public.mm_market_update_ad(
  p_ad_id bigint,
  p_description text,
  p_image_path text,
  p_channel_url text,
  p_group_url text,
  p_request_id uuid
)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select private.mm_market_update_ad(
    p_ad_id, p_description, p_image_path, p_channel_url, p_group_url, p_request_id
  );
$function$;

revoke all on function public.mm_market_update_ad(bigint,text,text,text,text,uuid)
  from public, anon;
grant execute on function public.mm_market_update_ad(bigint,text,text,text,text,uuid)
  to authenticated;
