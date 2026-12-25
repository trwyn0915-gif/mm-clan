create table if not exists private.mm_player_moderation (
  user_id uuid primary key references auth.users(id) on delete cascade,
  click_blocked_until timestamptz,
  post_blocked_until timestamptz,
  account_banned_until timestamptz,
  updated_by uuid references auth.users(id),
  updated_at timestamptz not null default pg_catalog.clock_timestamp()
);
alter table private.mm_player_moderation enable row level security;
revoke all on private.mm_player_moderation from public, anon, authenticated;

create table if not exists private.mm_player_moderation_audit (
  id bigint generated always as identity primary key,
  actor_user_id uuid not null references auth.users(id),
  target_user_id uuid not null references auth.users(id),
  player_id text not null,
  restriction_type text not null check (restriction_type in ('click','post','account')),
  action text not null check (action in ('block','unblock')),
  expires_at timestamptz,
  reason text not null,
  created_at timestamptz not null default pg_catalog.clock_timestamp()
);
alter table private.mm_player_moderation_audit enable row level security;
revoke all on private.mm_player_moderation_audit from public, anon, authenticated;

create or replace function private.mm_assert_player_allowed(p_user_id uuid,p_scope text)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_row private.mm_player_moderation%rowtype; v_now timestamptz:=pg_catalog.clock_timestamp();
begin
 if p_user_id is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select * into v_row from private.mm_player_moderation where user_id=p_user_id;
 if not found then return; end if;
 if v_row.account_banned_until is not null and v_row.account_banned_until>v_now then
   raise exception 'account_banned' using errcode='42501';
 end if;
 if p_scope='click' and v_row.click_blocked_until is not null and v_row.click_blocked_until>v_now then
   raise exception 'click_blocked' using errcode='42501';
 end if;
 if p_scope='post' and v_row.post_blocked_until is not null and v_row.post_blocked_until>v_now then
   raise exception 'post_blocked' using errcode='42501';
 end if;
end
$function$;
revoke all on function private.mm_assert_player_allowed(uuid,text) from public,anon,authenticated;

create or replace function private.mm_owner_moderation_get(p_player_id text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_target uuid; v_player_id text; v_row private.mm_player_moderation%rowtype; v_now timestamptz:=pg_catalog.clock_timestamp();
begin
 if v_actor is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if v_actor is distinct from 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid then raise exception 'owner_access_denied' using errcode='42501'; end if;
 if p_player_id is null or pg_catalog.upper(pg_catalog.btrim(p_player_id)) !~ '^MM_[A-Z0-9_]{4,60}$' then raise exception 'invalid_player_id' using errcode='22023'; end if;
 select user_id,player_id into v_target,v_player_id from private.mm_player_ids where player_id=pg_catalog.upper(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 select * into v_row from private.mm_player_moderation where user_id=v_target;
 return pg_catalog.jsonb_build_object(
  'success',true,'player_id',v_player_id,
  'click_blocked',coalesce(v_row.click_blocked_until>v_now,false),
  'click_blocked_until',v_row.click_blocked_until,
  'post_blocked',coalesce(v_row.post_blocked_until>v_now,false),
  'post_blocked_until',v_row.post_blocked_until,
  'account_banned',coalesce(v_row.account_banned_until>v_now,false),
  'account_banned_until',v_row.account_banned_until
 );
end
$function$;
create or replace function public.mm_owner_moderation_get(p_player_id text)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_owner_moderation_get(p_player_id); $function$;
revoke all on function private.mm_owner_moderation_get(text) from public,anon,authenticated;
revoke all on function public.mm_owner_moderation_get(text) from public,anon;
grant execute on function public.mm_owner_moderation_get(text) to authenticated;

create or replace function private.mm_owner_moderation_set(
 p_player_id text,p_restriction_type text,p_duration_hours integer,p_reason text
) returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid(); v_target uuid; v_player_id text; v_now timestamptz:=pg_catalog.clock_timestamp();
 v_until timestamptz; v_action text; v_reason text:=pg_catalog.left(pg_catalog.btrim(coalesce(p_reason,'')),300);
begin
 if v_actor is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if v_actor is distinct from 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid then raise exception 'owner_access_denied' using errcode='42501'; end if;
 if p_player_id is null or pg_catalog.upper(pg_catalog.btrim(p_player_id)) !~ '^MM_[A-Z0-9_]{4,60}$' then raise exception 'invalid_player_id' using errcode='22023'; end if;
 if p_restriction_type not in ('click','post','account') then raise exception 'invalid_restriction_type' using errcode='22023'; end if;
 if p_duration_hours is null or p_duration_hours < -1 or p_duration_hours > 87600 then raise exception 'invalid_duration' using errcode='22023'; end if;
 if p_duration_hours <> -1 and pg_catalog.length(v_reason)<3 then raise exception 'reason_required' using errcode='22023'; end if;
 select user_id,player_id into v_target,v_player_id from private.mm_player_ids where player_id=pg_catalog.upper(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 if v_target=v_actor then raise exception 'owner_target_not_allowed' using errcode='22023'; end if;
 if p_duration_hours=-1 then v_until:=null; v_action:='unblock';
 elsif p_duration_hours=0 then v_until:='infinity'::timestamptz; v_action:='block';
 else v_until:=v_now+pg_catalog.make_interval(hours=>p_duration_hours); v_action:='block'; end if;
 insert into private.mm_player_moderation(user_id,updated_by,updated_at)
 values(v_target,v_actor,v_now) on conflict(user_id) do update set updated_by=excluded.updated_by,updated_at=excluded.updated_at;
 if p_restriction_type='click' then update private.mm_player_moderation set click_blocked_until=v_until where user_id=v_target;
 elsif p_restriction_type='post' then update private.mm_player_moderation set post_blocked_until=v_until where user_id=v_target;
 else update private.mm_player_moderation set account_banned_until=v_until where user_id=v_target; end if;
 insert into private.mm_player_moderation_audit(actor_user_id,target_user_id,player_id,restriction_type,action,expires_at,reason)
 values(v_actor,v_target,v_player_id,p_restriction_type,v_action,v_until,case when p_duration_hours=-1 then 'رفع محدودیت توسط مالک' else v_reason end);
 return private.mm_owner_moderation_get(v_player_id);
end
$function$;
create or replace function public.mm_owner_moderation_set(
 p_player_id text,p_restriction_type text,p_duration_hours integer,p_reason text
) returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_owner_moderation_set(p_player_id,p_restriction_type,p_duration_hours,p_reason); $function$;
revoke all on function private.mm_owner_moderation_set(text,text,integer,text) from public,anon,authenticated;
revoke all on function public.mm_owner_moderation_set(text,text,integer,text) from public,anon;
grant execute on function public.mm_owner_moderation_set(text,text,integer,text) to authenticated;

do $migration$
declare v_def text; v_old text; v_new text; v_sig regprocedure;
begin
 v_sig:='private.mm_register_coin_click_batch(uuid[])'::regprocedure;
 v_def:=pg_catalog.pg_get_functiondef(v_sig);
 v_old:=E'  if v_user_id is null then\n    raise exception ''anonymous_session_required'' using errcode = ''28000'';\n  end if;';
 if pg_catalog.strpos(v_def,v_old)=0 then raise exception 'click function auth anchor mismatch; stopped'; end if;
 execute pg_catalog.replace(v_def,v_old,v_old||E'\n  perform private.mm_assert_player_allowed(v_user_id,''click'');');

 v_sig:='private.mm_buy_upgrade(text)'::regprocedure;
 v_def:=pg_catalog.pg_get_functiondef(v_sig);
 if pg_catalog.strpos(v_def,v_old)=0 then raise exception 'upgrade function auth anchor mismatch; stopped'; end if;
 execute pg_catalog.replace(v_def,v_old,v_old||E'\n  perform private.mm_assert_player_allowed(v_user_id,''click'');');

 v_sig:='private.mm_market_create_ad(text,text,text,text,uuid)'::regprocedure;
 v_def:=pg_catalog.pg_get_functiondef(v_sig);
 v_old:=E'  if v_uid is null then raise exception ''authentication_required'' using errcode=''28000''; end if;';
 if pg_catalog.strpos(v_def,v_old)=0 then raise exception 'market create auth anchor mismatch; stopped'; end if;
 execute pg_catalog.replace(v_def,v_old,v_old||E'\n  perform private.mm_assert_player_allowed(v_uid,''post'');');

 v_sig:='private.mm_market_update_ad(bigint,text,text,text,text,uuid)'::regprocedure;
 v_def:=pg_catalog.pg_get_functiondef(v_sig);
 v_old:=E'  if v_uid is null then\n    raise exception ''authentication_required'' using errcode = ''28000'';\n  end if;';
 if pg_catalog.strpos(v_def,v_old)=0 then raise exception 'market update auth anchor mismatch; stopped'; end if;
 execute pg_catalog.replace(v_def,v_old,v_old||E'\n  perform private.mm_assert_player_allowed(v_uid,''post'');');
end
$migration$;
