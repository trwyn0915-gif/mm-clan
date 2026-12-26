
-- Private player-to-player messaging. All access is mediated by authenticated RPCs.
create table private.mm_dm_conversations (
  id uuid primary key default pg_catalog.gen_random_uuid(),
  user_low uuid not null references auth.users(id) on delete cascade,
  user_high uuid not null references auth.users(id) on delete cascade,
  requested_by uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending','accepted','declined')),
  created_at timestamptz not null default pg_catalog.clock_timestamp(),
  updated_at timestamptz not null default pg_catalog.clock_timestamp(),
  last_message_at timestamptz not null default pg_catalog.clock_timestamp(),
  constraint mm_dm_distinct_users check (user_low < user_high),
  constraint mm_dm_requester_participant check (requested_by = user_low or requested_by = user_high),
  constraint mm_dm_unique_pair unique (user_low,user_high)
);
create index mm_dm_conversations_low_recent_idx on private.mm_dm_conversations(user_low,last_message_at desc);
create index mm_dm_conversations_high_recent_idx on private.mm_dm_conversations(user_high,last_message_at desc);

create table private.mm_dm_messages (
  id bigint generated always as identity primary key,
  conversation_id uuid not null references private.mm_dm_conversations(id) on delete cascade,
  sender_user_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (pg_catalog.char_length(pg_catalog.btrim(body)) between 1 and 500),
  created_at timestamptz not null default pg_catalog.clock_timestamp(),
  read_at timestamptz
);
create index mm_dm_messages_conversation_idx on private.mm_dm_messages(conversation_id,id desc);
create index mm_dm_messages_sender_recent_idx on private.mm_dm_messages(sender_user_id,created_at desc);

create table private.mm_dm_blocks (
  blocker_user_id uuid not null references auth.users(id) on delete cascade,
  blocked_user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default pg_catalog.clock_timestamp(),
  primary key(blocker_user_id,blocked_user_id),
  constraint mm_dm_no_self_block check (blocker_user_id <> blocked_user_id)
);

create table private.mm_dm_reports (
  id bigint generated always as identity primary key,
  reporter_user_id uuid not null references auth.users(id) on delete cascade,
  message_id bigint not null references private.mm_dm_messages(id) on delete cascade,
  reason text not null check (reason in ('spam','harassment','inappropriate','other')),
  details text not null default '' check (pg_catalog.char_length(details) <= 300),
  created_at timestamptz not null default pg_catalog.clock_timestamp(),
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id) on delete set null,
  unique(reporter_user_id,message_id)
);
create index mm_dm_reports_open_idx on private.mm_dm_reports(created_at desc) where resolved_at is null;

create table private.mm_dm_profile_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  balance_public boolean not null default false,
  updated_at timestamptz not null default pg_catalog.clock_timestamp()
);

alter table private.mm_dm_conversations enable row level security;
alter table private.mm_dm_messages enable row level security;
alter table private.mm_dm_blocks enable row level security;
alter table private.mm_dm_reports enable row level security;
alter table private.mm_dm_profile_settings enable row level security;
revoke all on table private.mm_dm_conversations,private.mm_dm_messages,private.mm_dm_blocks,private.mm_dm_reports,private.mm_dm_profile_settings from public,anon,authenticated;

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
 select coalesce(balance_public,false) into v_balance_public
  from private.mm_dm_profile_settings where user_id=v_target;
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

create or replace function private.mm_dm_set_balance_visibility(p_visible boolean)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid();
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 insert into private.mm_dm_profile_settings(user_id,balance_public,updated_at)
 values(v_uid,coalesce(p_visible,false),pg_catalog.clock_timestamp())
 on conflict(user_id) do update set balance_public=excluded.balance_public,updated_at=excluded.updated_at;
 return pg_catalog.jsonb_build_object('success',true,'balance_public',coalesce(p_visible,false));
end
$function$;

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
 v_low:=least(v_uid,v_target); v_high:=greatest(v_uid,v_target);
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

create or replace function private.mm_dm_list_conversations()
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_rows jsonb;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'conversation_id',q.id,'status',q.status,'is_request_incoming',(q.status='pending' and q.requested_by<>v_uid),
  'other_player_id',q.other_player_id,'avatar_character_id',q.avatar_character_id,'avatar_colour',q.avatar_colour,
  'last_message',q.last_message,'last_message_at',q.last_message_at,'unread_count',q.unread_count
 ) order by q.last_message_at desc),'[]'::jsonb) into v_rows
 from (
  select c.id,c.status,c.requested_by,other_ids.player_id other_player_id,
   coalesce(av.selected_character_id,'robot') avatar_character_id,coalesce(av.selected_colour,'blue') avatar_colour,
   latest.body last_message,c.last_message_at,
   (select pg_catalog.count(*) from private.mm_dm_messages unread
    where unread.conversation_id=c.id and unread.sender_user_id<>v_uid and unread.read_at is null) unread_count
  from private.mm_dm_conversations c
  join private.mm_player_ids other_ids on other_ids.user_id=case when c.user_low=v_uid then c.user_high else c.user_low end
  left join private.mm_player_avatar_state av on av.user_id=other_ids.user_id
  left join lateral(select m.body from private.mm_dm_messages m where m.conversation_id=c.id order by m.id desc limit 1) latest on true
  where (c.user_low=v_uid or c.user_high=v_uid) and c.status<>'declined'
   and not exists(select 1 from private.mm_dm_blocks b where
    (b.blocker_user_id=v_uid and b.blocked_user_id=other_ids.user_id) or
    (b.blocker_user_id=other_ids.user_id and b.blocked_user_id=v_uid))
  order by c.last_message_at desc limit 100
 ) q;
 return v_rows;
end
$function$;

create or replace function private.mm_dm_list_messages(p_conversation_id uuid,p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_rows jsonb;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if p_conversation_id is null then raise exception 'invalid_conversation' using errcode='22023'; end if;
 if not exists(select 1 from private.mm_dm_conversations c where c.id=p_conversation_id
   and (c.user_low=v_uid or c.user_high=v_uid)) then
  raise exception 'conversation_not_found' using errcode='P0002';
 end if;
 if exists(select 1 from private.mm_dm_conversations c where c.id=p_conversation_id
   and exists(select 1 from private.mm_dm_blocks b where
    (b.blocker_user_id=v_uid and b.blocked_user_id=case when c.user_low=v_uid then c.user_high else c.user_low end)
    or (b.blocker_user_id=case when c.user_low=v_uid then c.user_high else c.user_low end and b.blocked_user_id=v_uid))) then
  raise exception 'messaging_blocked' using errcode='42501';
 end if;
 update private.mm_dm_messages set read_at=pg_catalog.clock_timestamp()
  where conversation_id=p_conversation_id and sender_user_id<>v_uid and read_at is null;
 select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'id',m.id,'sender_player_id',ids.player_id,'body',m.body,'created_at',m.created_at,
  'is_mine',(m.sender_user_id=v_uid),'read_at',m.read_at
 ) order by m.id),'[]'::jsonb) into v_rows
 from (select * from private.mm_dm_messages where conversation_id=p_conversation_id
  order by id desc limit greatest(1,least(coalesce(p_limit,50),100))) m
 join private.mm_player_ids ids on ids.user_id=m.sender_user_id;
 return v_rows;
end
$function$;

create or replace function private.mm_dm_accept_request(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_conv private.mm_dm_conversations%rowtype; v_other uuid;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select * into v_conv from private.mm_dm_conversations where id=p_conversation_id for update;
 if not found or (v_conv.user_low<>v_uid and v_conv.user_high<>v_uid) then raise exception 'conversation_not_found' using errcode='P0002'; end if;
 if v_conv.status<>'pending' or v_conv.requested_by=v_uid then raise exception 'request_not_available' using errcode='P0001'; end if;
 v_other:=case when v_conv.user_low=v_uid then v_conv.user_high else v_conv.user_low end;
 if exists(select 1 from private.mm_dm_blocks b where (b.blocker_user_id=v_uid and b.blocked_user_id=v_other) or (b.blocker_user_id=v_other and b.blocked_user_id=v_uid)) then raise exception 'messaging_blocked' using errcode='42501'; end if;
 update private.mm_dm_conversations set status='accepted',updated_at=pg_catalog.clock_timestamp() where id=p_conversation_id;
 return pg_catalog.jsonb_build_object('success',true);
end
$function$;

create or replace function private.mm_dm_decline_request(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid();
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 update private.mm_dm_conversations set status='declined',updated_at=pg_catalog.clock_timestamp()
  where id=p_conversation_id and (user_low=v_uid or user_high=v_uid) and requested_by<>v_uid and status='pending';
 if not found then raise exception 'request_not_available' using errcode='P0001'; end if;
 return pg_catalog.jsonb_build_object('success',true);
end
$function$;

create or replace function private.mm_dm_block_player(p_player_id text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_target uuid;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select user_id into v_target from private.mm_player_ids where pg_catalog.lower(player_id)=pg_catalog.lower(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 if v_target=v_uid then raise exception 'cannot_block_self' using errcode='22023'; end if;
 insert into private.mm_dm_blocks(blocker_user_id,blocked_user_id) values(v_uid,v_target) on conflict do nothing;
 return pg_catalog.jsonb_build_object('success',true);
end
$function$;

create or replace function private.mm_dm_unblock_player(p_player_id text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_target uuid;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select user_id into v_target from private.mm_player_ids where pg_catalog.lower(player_id)=pg_catalog.lower(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 delete from private.mm_dm_blocks where blocker_user_id=v_uid and blocked_user_id=v_target;
 return pg_catalog.jsonb_build_object('success',true);
end
$function$;

create or replace function private.mm_dm_report_message(p_message_id bigint,p_reason text,p_details text default '')
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_conv private.mm_dm_conversations%rowtype; v_sender uuid; v_count integer; v_report_id bigint;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if p_reason not in ('spam','harassment','inappropriate','other') then raise exception 'invalid_report_reason' using errcode='22023'; end if;
 select c.* into v_conv from private.mm_dm_messages m join private.mm_dm_conversations c on c.id=m.conversation_id
  where m.id=p_message_id and (c.user_low=v_uid or c.user_high=v_uid);
 if not found then raise exception 'message_not_found' using errcode='P0002'; end if;
 select sender_user_id into v_sender from private.mm_dm_messages where id=p_message_id;
 if v_sender=v_uid then raise exception 'cannot_report_own_message' using errcode='22023'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_uid::text,91376022));
 select pg_catalog.count(*) into v_count from private.mm_dm_reports where reporter_user_id=v_uid and created_at>=pg_catalog.clock_timestamp()-interval '10 minutes';
 if v_count>=3 then raise exception 'report_rate_limited' using errcode='P0001'; end if;
 insert into private.mm_dm_reports(reporter_user_id,message_id,reason,details)
  values(v_uid,p_message_id,p_reason,pg_catalog.left(pg_catalog.btrim(coalesce(p_details,'')),300))
  on conflict(reporter_user_id,message_id) do nothing returning id into v_report_id;
 if v_report_id is null then raise exception 'message_already_reported' using errcode='P0001'; end if;
 return pg_catalog.jsonb_build_object('success',true,'report_id',v_report_id);
end
$function$;

create or replace function private.mm_dm_admin_list_reports()
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_rows jsonb;
begin
 if v_uid is distinct from 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid then raise exception 'admin_required' using errcode='42501'; end if;
 select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'id',r.id,'reporter_player_id',reporter.player_id,'sender_player_id',sender.player_id,
  'message',m.body,'reason',r.reason,'details',r.details,'created_at',r.created_at
 ) order by r.created_at desc),'[]'::jsonb) into v_rows
 from private.mm_dm_reports r
 join private.mm_dm_messages m on m.id=r.message_id
 join private.mm_player_ids reporter on reporter.user_id=r.reporter_user_id
 join private.mm_player_ids sender on sender.user_id=m.sender_user_id
 where r.resolved_at is null limit 100;
 return v_rows;
end
$function$;

create or replace function private.mm_dm_admin_resolve_report(p_report_id bigint)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid();
begin
 if v_uid is distinct from 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid then raise exception 'admin_required' using errcode='42501'; end if;
 update private.mm_dm_reports set resolved_at=pg_catalog.clock_timestamp(),resolved_by=v_uid
  where id=p_report_id and resolved_at is null;
 if not found then raise exception 'report_not_found' using errcode='P0002'; end if;
 return pg_catalog.jsonb_build_object('success',true);
end
$function$;

-- Public RPC wrappers are deliberately callable only by authenticated game sessions.
create or replace function public.mm_dm_get_profile(p_player_id text) returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_get_profile(p_player_id); $function$;
create or replace function public.mm_dm_set_balance_visibility(p_visible boolean) returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_set_balance_visibility(p_visible); $function$;
create or replace function public.mm_dm_send(p_player_id text,p_body text) returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_send(p_player_id,p_body); $function$;
create or replace function public.mm_dm_list_conversations() returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_list_conversations(); $function$;
create or replace function public.mm_dm_list_messages(p_conversation_id uuid,p_limit integer default 50) returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_list_messages(p_conversation_id,p_limit); $function$;
create or replace function public.mm_dm_accept_request(p_conversation_id uuid) returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_accept_request(p_conversation_id); $function$;
create or replace function public.mm_dm_decline_request(p_conversation_id uuid) returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_decline_request(p_conversation_id); $function$;
create or replace function public.mm_dm_block_player(p_player_id text) returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_block_player(p_player_id); $function$;
create or replace function public.mm_dm_unblock_player(p_player_id text) returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_unblock_player(p_player_id); $function$;
create or replace function public.mm_dm_report_message(p_message_id bigint,p_reason text,p_details text default '') returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_report_message(p_message_id,p_reason,p_details); $function$;
create or replace function public.mm_dm_admin_list_reports() returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_admin_list_reports(); $function$;
create or replace function public.mm_dm_admin_resolve_report(p_report_id bigint) returns jsonb language sql security definer set search_path='' as $function$ select private.mm_dm_admin_resolve_report(p_report_id); $function$;

revoke all on function private.mm_dm_get_profile(text),private.mm_dm_set_balance_visibility(boolean),private.mm_dm_send(text,text),
 private.mm_dm_list_conversations(),private.mm_dm_list_messages(uuid,integer),private.mm_dm_accept_request(uuid),
 private.mm_dm_decline_request(uuid),private.mm_dm_block_player(text),private.mm_dm_unblock_player(text),
 private.mm_dm_report_message(bigint,text,text),private.mm_dm_admin_list_reports(),private.mm_dm_admin_resolve_report(bigint)
 from public,anon,authenticated;
grant execute on function private.mm_dm_get_profile(text),private.mm_dm_set_balance_visibility(boolean),private.mm_dm_send(text,text),
 private.mm_dm_list_conversations(),private.mm_dm_list_messages(uuid,integer),private.mm_dm_accept_request(uuid),
 private.mm_dm_decline_request(uuid),private.mm_dm_block_player(text),private.mm_dm_unblock_player(text),
 private.mm_dm_report_message(bigint,text,text),private.mm_dm_admin_list_reports(),private.mm_dm_admin_resolve_report(bigint)
 to authenticated;

revoke all on function public.mm_dm_get_profile(text),public.mm_dm_set_balance_visibility(boolean),public.mm_dm_send(text,text),
 public.mm_dm_list_conversations(),public.mm_dm_list_messages(uuid,integer),public.mm_dm_accept_request(uuid),
 public.mm_dm_decline_request(uuid),public.mm_dm_block_player(text),public.mm_dm_unblock_player(text),
 public.mm_dm_report_message(bigint,text,text),public.mm_dm_admin_list_reports(),public.mm_dm_admin_resolve_report(bigint)
 from public,anon;
grant execute on function public.mm_dm_get_profile(text),public.mm_dm_set_balance_visibility(boolean),public.mm_dm_send(text,text),
 public.mm_dm_list_conversations(),public.mm_dm_list_messages(uuid,integer),public.mm_dm_accept_request(uuid),
 public.mm_dm_decline_request(uuid),public.mm_dm_block_player(text),public.mm_dm_unblock_player(text),
 public.mm_dm_report_message(bigint,text,text),public.mm_dm_admin_list_reports(),public.mm_dm_admin_resolve_report(bigint)
 to authenticated;
