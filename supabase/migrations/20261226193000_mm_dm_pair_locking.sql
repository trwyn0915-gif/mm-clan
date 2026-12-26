
-- Serialize sends, accepts, and block changes for each player pair.
create or replace function private.mm_dm_send(p_player_id text,p_body text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_uid uuid:=auth.uid(); v_target uuid; v_target_id text; v_low uuid; v_high uuid;
 v_conv private.mm_dm_conversations%rowtype; v_body text:=pg_catalog.btrim(coalesce(p_body,''));
 v_recent_min integer; v_recent_day integer; v_pending integer; v_message_id bigint; v_status text;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if pg_catalog.char_length(v_body) not between 1 and 500 then raise exception 'invalid_message_length' using errcode='22023'; end if;
 if p_player_id is null or pg_catalog.char_length(pg_catalog.btrim(p_player_id)) not between 1 and 80 then raise exception 'invalid_player_id' using errcode='22023'; end if;
 select user_id,player_id into v_target,v_target_id from private.mm_player_ids
  where pg_catalog.lower(player_id)=pg_catalog.lower(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 if v_target=v_uid then raise exception 'cannot_message_self' using errcode='22023'; end if;
 v_low:=least(v_uid,v_target); v_high:=greatest(v_uid,v_target);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_low::text||':'||v_high::text,91376023));
 if exists(select 1 from private.mm_dm_blocks b where
   (b.blocker_user_id=v_uid and b.blocked_user_id=v_target) or
   (b.blocker_user_id=v_target and b.blocked_user_id=v_uid)) then
  raise exception 'messaging_blocked' using errcode='42501';
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_uid::text,91376021));
 select pg_catalog.count(*) into v_recent_min from private.mm_dm_messages
  where sender_user_id=v_uid and created_at>=pg_catalog.clock_timestamp()-interval '1 minute';
 select pg_catalog.count(*) into v_recent_day from private.mm_dm_messages
  where sender_user_id=v_uid and created_at>=pg_catalog.clock_timestamp()-interval '24 hours';
 if v_recent_min>=12 or v_recent_day>=100 then raise exception 'message_rate_limited' using errcode='P0001'; end if;
 select pg_catalog.count(*) into v_pending from private.mm_dm_conversations
  where requested_by=v_uid and status='pending';
 select * into v_conv from private.mm_dm_conversations
  where user_low=v_low and user_high=v_high for update;
 if not found then
  if v_pending>=5 then raise exception 'too_many_pending_requests' using errcode='P0001'; end if;
  insert into private.mm_dm_conversations(user_low,user_high,requested_by,status)
   values(v_low,v_high,v_uid,'pending') returning * into v_conv;
 elsif v_conv.status='declined' then
  if v_conv.requested_by=v_uid then raise exception 'message_request_declined' using errcode='42501'; end if;
  if v_pending>=5 then raise exception 'too_many_pending_requests' using errcode='P0001'; end if;
  update private.mm_dm_conversations set requested_by=v_uid,status='pending',
   updated_at=pg_catalog.clock_timestamp(),last_message_at=pg_catalog.clock_timestamp()
   where id=v_conv.id returning * into v_conv;
 elsif v_conv.status='pending' then
  if v_conv.requested_by=v_uid then raise exception 'pending_request_already_sent' using errcode='P0001'; end if;
  raise exception 'accept_message_request_first' using errcode='P0001';
 end if;
 insert into private.mm_dm_messages(conversation_id,sender_user_id,body)
  values(v_conv.id,v_uid,v_body) returning id into v_message_id;
 update private.mm_dm_conversations set last_message_at=pg_catalog.clock_timestamp(),
  updated_at=pg_catalog.clock_timestamp() where id=v_conv.id;
 v_status:=v_conv.status;
 return pg_catalog.jsonb_build_object('success',true,'conversation_id',v_conv.id,'message_id',v_message_id,'status',v_status,'recipient_player_id',v_target_id);
end
$function$;

create or replace function private.mm_dm_block_player(p_player_id text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_target uuid; v_low uuid; v_high uuid;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select user_id into v_target from private.mm_player_ids where pg_catalog.lower(player_id)=pg_catalog.lower(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 if v_target=v_uid then raise exception 'cannot_block_self' using errcode='22023'; end if;
 v_low:=least(v_uid,v_target);v_high:=greatest(v_uid,v_target);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_low::text||':'||v_high::text,91376023));
 insert into private.mm_dm_blocks(blocker_user_id,blocked_user_id) values(v_uid,v_target) on conflict do nothing;
 return pg_catalog.jsonb_build_object('success',true);
end
$function$;

create or replace function private.mm_dm_unblock_player(p_player_id text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_target uuid; v_low uuid; v_high uuid;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select user_id into v_target from private.mm_player_ids where pg_catalog.lower(player_id)=pg_catalog.lower(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 v_low:=least(v_uid,v_target);v_high:=greatest(v_uid,v_target);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_low::text||':'||v_high::text,91376023));
 delete from private.mm_dm_blocks where blocker_user_id=v_uid and blocked_user_id=v_target;
 return pg_catalog.jsonb_build_object('success',true);
end
$function$;

create or replace function private.mm_dm_accept_request(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_conv private.mm_dm_conversations%rowtype; v_other uuid; v_low uuid; v_high uuid;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select * into v_conv from private.mm_dm_conversations where id=p_conversation_id;
 if not found or (v_conv.user_low<>v_uid and v_conv.user_high<>v_uid) then raise exception 'conversation_not_found' using errcode='P0002'; end if;
 v_low:=v_conv.user_low;v_high:=v_conv.user_high;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_low::text||':'||v_high::text,91376023));
 select * into v_conv from private.mm_dm_conversations where id=p_conversation_id for update;
 if v_conv.status<>'pending' or v_conv.requested_by=v_uid then raise exception 'request_not_available' using errcode='P0001'; end if;
 v_other:=case when v_conv.user_low=v_uid then v_conv.user_high else v_conv.user_low end;
 if exists(select 1 from private.mm_dm_blocks b where (b.blocker_user_id=v_uid and b.blocked_user_id=v_other) or (b.blocker_user_id=v_other and b.blocked_user_id=v_uid)) then raise exception 'messaging_blocked' using errcode='42501'; end if;
 update private.mm_dm_conversations set status='accepted',updated_at=pg_catalog.clock_timestamp() where id=p_conversation_id;
 return pg_catalog.jsonb_build_object('success',true);
end
$function$;
