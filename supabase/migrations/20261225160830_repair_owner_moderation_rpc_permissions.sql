-- Repair authenticated RPC access for owner-only moderation controls.
-- The public wrappers are SECURITY DEFINER; the private functions still enforce
-- the immutable owner auth UUID before reading or changing moderation data.
create or replace function public.mm_owner_moderation_get(p_player_id text)
returns jsonb
language sql
security definer
set search_path=''
as $function$
 select private.mm_owner_moderation_get(p_player_id);
$function$;

create or replace function public.mm_owner_moderation_set(
 p_player_id text,
 p_restriction_type text,
 p_duration_hours integer,
 p_reason text
)
returns jsonb
language sql
security definer
set search_path=''
as $function$
 select private.mm_owner_moderation_set(
  p_player_id,
  p_restriction_type,
  p_duration_hours,
  p_reason
 );
$function$;

revoke all on function public.mm_owner_moderation_get(text) from public, anon;
revoke all on function public.mm_owner_moderation_set(text,text,integer,text) from public, anon;
grant execute on function public.mm_owner_moderation_get(text) to authenticated;
grant execute on function public.mm_owner_moderation_set(text,text,integer,text) to authenticated;

-- Keep permanent click restrictions aligned with the same expiry semantics
-- as post and account restrictions; PostgreSQL timestamps support infinity.
create or replace function private.mm_owner_moderation_set(
 p_player_id text,
 p_restriction_type text,
 p_duration_hours integer,
 p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid();
 v_target uuid;
 v_player_id text;
 v_now timestamptz:=pg_catalog.clock_timestamp();
 v_until timestamptz;
 v_action text;
 v_reason text:=pg_catalog.left(pg_catalog.btrim(coalesce(p_reason,'')),300);
begin
 if v_actor is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if v_actor is distinct from 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid then raise exception 'owner_access_denied' using errcode='42501'; end if;
 if p_player_id is null or pg_catalog.upper(pg_catalog.btrim(p_player_id)) !~ '^MM_[A-Z0-9_]{4,60}$' then raise exception 'invalid_player_id' using errcode='22023'; end if;
 if p_restriction_type is null or p_restriction_type not in ('click','post','account') then raise exception 'invalid_restriction_type' using errcode='22023'; end if;
 if p_duration_hours is null or p_duration_hours < -1 or p_duration_hours > 87600 then raise exception 'invalid_duration' using errcode='22023'; end if;
 if p_duration_hours <> -1 and pg_catalog.length(v_reason)<3 then raise exception 'reason_required' using errcode='22023'; end if;
 select user_id,player_id into v_target,v_player_id from private.mm_player_ids where player_id=pg_catalog.upper(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 if v_target=v_actor then raise exception 'owner_target_not_allowed' using errcode='22023'; end if;
 if p_duration_hours=-1 then v_until:=null; v_action:='unblock';
 elsif p_duration_hours=0 then v_until:='infinity'::timestamptz; v_action:='block';
 else v_until:=v_now+pg_catalog.make_interval(hours=>p_duration_hours); v_action:='block'; end if;
 insert into private.mm_player_moderation(user_id,updated_by,updated_at)
 values(v_target,v_actor,v_now)
 on conflict(user_id) do update set updated_by=excluded.updated_by,updated_at=excluded.updated_at;
 if p_restriction_type='click' then
  update private.mm_player_moderation set click_blocked_until=v_until where user_id=v_target;
  insert into private.mm_click_penalties(user_id,consecutive_violations,blocked_until,updated_at)
  values(v_target,0,v_until,v_now)
  on conflict(user_id) do update set blocked_until=excluded.blocked_until,updated_at=excluded.updated_at;
 elsif p_restriction_type='post' then
  update private.mm_player_moderation set post_blocked_until=v_until where user_id=v_target;
 else
  update private.mm_player_moderation set account_banned_until=v_until where user_id=v_target;
 end if;
 insert into private.mm_player_moderation_audit(actor_user_id,target_user_id,player_id,restriction_type,action,expires_at,reason)
 values(v_actor,v_target,v_player_id,p_restriction_type,v_action,v_until,
  case when p_duration_hours=-1 then 'رفع محدودیت توسط مالک' else v_reason end);
 return private.mm_owner_moderation_get(v_player_id);
end
$function$;
