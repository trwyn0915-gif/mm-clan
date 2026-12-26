
-- Keep private-schema access behind authenticated, non-exposed RPC wrappers.
grant usage on schema private to authenticated;

create or replace function public.mm_dm_get_profile(p_player_id text)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_get_profile(p_player_id); $function$;
create or replace function public.mm_dm_set_balance_visibility(p_visible boolean)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_set_balance_visibility(p_visible); $function$;
create or replace function public.mm_dm_send(p_player_id text,p_body text)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_send(p_player_id,p_body); $function$;
create or replace function public.mm_dm_list_conversations()
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_list_conversations(); $function$;
create or replace function public.mm_dm_list_messages(p_conversation_id uuid,p_limit integer default 50)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_list_messages(p_conversation_id,p_limit); $function$;
create or replace function public.mm_dm_accept_request(p_conversation_id uuid)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_accept_request(p_conversation_id); $function$;
create or replace function public.mm_dm_decline_request(p_conversation_id uuid)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_decline_request(p_conversation_id); $function$;
create or replace function public.mm_dm_block_player(p_player_id text)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_block_player(p_player_id); $function$;
create or replace function public.mm_dm_unblock_player(p_player_id text)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_unblock_player(p_player_id); $function$;
create or replace function public.mm_dm_report_message(p_message_id bigint,p_reason text,p_details text default '')
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_report_message(p_message_id,p_reason,p_details); $function$;
create or replace function public.mm_dm_admin_list_reports()
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_admin_list_reports(); $function$;
create or replace function public.mm_dm_admin_resolve_report(p_report_id bigint)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_dm_admin_resolve_report(p_report_id); $function$;

create or replace function private.mm_dm_get_profile(p_player_id text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_uid uuid:=auth.uid(); v_target uuid; v_id text; v_avatar_id text; v_colour text;
 v_joined timestamptz; v_upgrades integer; v_rank bigint; v_balance bigint;
 v_balance_public boolean:=false;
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
 select pg_catalog.count(*)+1 into v_rank from private.mm_wallets w
  where w.balance>coalesce(v_balance,-1);
 return pg_catalog.jsonb_build_object(
  'player_id',v_id,'avatar',pg_catalog.jsonb_build_object('character_id',coalesce(v_avatar_id,'robot'),'colour',coalesce(v_colour,'blue')),
  'joined_at',v_joined,'upgrade_count',coalesce(v_upgrades,0),'rank',v_rank,
  'is_me',(v_uid=v_target),'balance_visible',(v_uid=v_target or v_balance_public),
  'balance',case when v_uid=v_target or v_balance_public then v_balance else null end
 );
end
$function$;

create or replace function private.mm_dm_admin_list_reports()
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_rows jsonb;
begin
 if v_uid is distinct from 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid then raise exception 'admin_required' using errcode='42501'; end if;
 select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'id',q.id,'reporter_player_id',q.reporter_player_id,'sender_player_id',q.sender_player_id,
  'message',q.message,'reason',q.reason,'details',q.details,'created_at',q.created_at
 ) order by q.created_at desc),'[]'::jsonb) into v_rows
 from (
  select r.id,reporter.player_id reporter_player_id,sender.player_id sender_player_id,
   m.body message,r.reason,r.details,r.created_at
  from private.mm_dm_reports r
  join private.mm_dm_messages m on m.id=r.message_id
  join private.mm_player_ids reporter on reporter.user_id=r.reporter_user_id
  join private.mm_player_ids sender on sender.user_id=m.sender_user_id
  where r.resolved_at is null order by r.created_at desc limit 100
 ) q;
 return v_rows;
end
$function$;
