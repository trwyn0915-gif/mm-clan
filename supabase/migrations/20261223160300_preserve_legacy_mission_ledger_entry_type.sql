-- Preserve the still-callable legacy mission reward RPC when adding marketplace ledger types.
-- No wallet rows or balances are modified.
alter table private.mm_store_coin_ledger
  drop constraint if exists mm_store_coin_ledger_entry_type_check;

alter table private.mm_store_coin_ledger
  add constraint mm_store_coin_ledger_entry_type_check
  check (entry_type = any (array[
    'daily_reward',
    'gift_code_create',
    'gift_code_redeem',
    'gift_code_expired_burn',
    'admin_credit',
    'owner_adjustment',
    'owner_player_zero',
    'mission_reward',
    'market_ad_publish',
    'market_ad_edit',
    'market_ad_bump'
  ]));
