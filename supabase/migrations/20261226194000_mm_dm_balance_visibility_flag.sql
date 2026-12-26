
create or replace function private.mm_dm_get_profile(p_player_id text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_uid uuid:=auth.uid(); v_target uuid; v_id text; v_avatar_id text; v_colour text;
 v_joined timestamptz; v_upgrades integer; v_rank bigint; v_balance bigint;
 v_balance_public boolean:=false; v_blocked_by_me boolean:=false; v_blocked_me boolean:=false;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if p_player_id is null or pg_catalog.char_length(pg_catalog.btrim(p_player_id)) not between 1 and 80 then
  raise exception 'invalid_player_id' using errcode='22023';
 end if;
 select user_id,player_id into v_target,v_id from private.mm_player_ids
  where pg_catalog.lower(player_id)=pg_catalog.lower(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 select selected_character_id,selected_colour into v_avatar_id,v_colour
  from private.mm_player_avatar_state where user_id=v_target;
 select created_at into v_joined from private.mm_player_ids where user_id=v_target;
 select pg_catalog.cardinality(purchased_upgrades) into v_upgrades
  from private.mm_player_progress where user_id=v_target;
 select balance into v_balance from private.mm_wallets where user_id=v_target;
 select coalesce((select balance_public from private.mm_dm_profile_settings where user_id=v_target),false)
  into v_balance_public;
 select exists(select 1 from private.mm_dm_blocks where blocker_user_id=v_uid and blocked_user_id=v_target) into v_blocked_by_me;
 select exists(select 1 from private.mm_dm_blocks where blocker_user_id=v_target and blocked_user_id=v_uid) into v_blocked_me;
 select pg_catalog.count(*)+1 into v_rank from private.mm_wallets w
  where w.balance>coalesce(v_balance,-1);
 return pg_catalog.jsonb_build_object(
  'player_id',v_id,'avatar',pg_catalog.jsonb_build_object('character_id',coalesce(v_avatar_id,'robot'),'colour',coalesce(v_colour,'blue')),
  'joined_at',v_joined,'upgrade_count',coalesce(v_upgrades,0),'rank',v_rank,
  'is_me',(v_uid=v_target),'balance_public',v_balance_public,
  'balance_visible',(v_uid=v_target or v_balance_public),
  'balance',case when v_uid=v_target or v_balance_public then v_balance else null end,
  'is_blocked_by_me',v_blocked_by_me,'is_blocked_me',v_blocked_me
 );
end
$function$;
