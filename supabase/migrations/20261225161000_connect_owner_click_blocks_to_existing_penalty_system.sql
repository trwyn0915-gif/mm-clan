create or replace function private.mm_owner_moderation_get(p_player_id text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid(); v_target uuid; v_player_id text;
 v_row private.mm_player_moderation%rowtype; v_click_until timestamptz;
 v_now timestamptz:=pg_catalog.clock_timestamp();
begin
 if v_actor is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if v_actor is distinct from 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid then raise exception 'owner_access_denied' using errcode='42501'; end if;
 if p_player_id is null or pg_catalog.upper(pg_catalog.btrim(p_player_id)) !~ '^MM_[A-Z0-9_]{4,60}$' then raise exception 'invalid_player_id' using errcode='22023'; end if;
 select user_id,player_id into v_target,v_player_id from private.mm_player_ids where player_id=pg_catalog.upper(pg_catalog.btrim(p_player_id));
 if v_target is null then raise exception 'player_not_found' using errcode='P0002'; end if;
 select * into v_row from private.mm_player_moderation where user_id=v_target;
 select blocked_until into v_click_until from private.mm_click_penalties where user_id=v_target;
 return pg_catalog.jsonb_build_object(
  'success',true,'player_id',v_player_id,
  'click_blocked',coalesce(v_row.click_blocked_until>v_now,false) or coalesce(v_click_until>v_now,false),
  'click_blocked_until',case when v_row.click_blocked_until is null then v_click_until when v_click_until is null then v_row.click_blocked_until else greatest(v_row.click_blocked_until,v_click_until) end,
  'post_blocked',coalesce(v_row.post_blocked_until>v_now,false),
  'post_blocked_until',v_row.post_blocked_until,
  'account_banned',coalesce(v_row.account_banned_until>v_now,false),
  'account_banned_until',v_row.account_banned_until
 );
end
$function$;

create or replace function private.mm_owner_moderation_set(
 p_player_id text,p_restriction_type text,p_duration_hours integer,p_reason text
) returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid(); v_target uuid; v_player_id text; v_now timestamptz:=pg_catalog.clock_timestamp();
 v_until timestamptz; v_action text; v_reason text:=pg_catalog.left(pg_catalog.btrim(coalesce(p_reason,'')),300);
 v_click_until timestamptz;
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
 values(v_target,v_actor,v_now) on conflict(user_id) do update set updated_by=excluded.updated_by,updated_at=excluded.updated_at;
 if p_restriction_type='click' then
  update private.mm_player_moderation set click_blocked_until=v_until where user_id=v_target;
  v_click_until:=case when v_until='infinity'::timestamptz then v_now+interval '60 years' else v_until end;
  insert into private.mm_click_penalties(user_id,consecutive_violations,blocked_until,updated_at)
  values(v_target,0,v_click_until,v_now)
  on conflict(user_id) do update set blocked_until=excluded.blocked_until,updated_at=excluded.updated_at;
 elsif p_restriction_type='post' then update private.mm_player_moderation set post_blocked_until=v_until where user_id=v_target;
 else update private.mm_player_moderation set account_banned_until=v_until where user_id=v_target; end if;
 insert into private.mm_player_moderation_audit(actor_user_id,target_user_id,player_id,restriction_type,action,expires_at,reason)
 values(v_actor,v_target,v_player_id,p_restriction_type,v_action,v_until,case when p_duration_hours=-1 then 'رفع محدودیت توسط مالک' else v_reason end);
 return private.mm_owner_moderation_get(v_player_id);
end
$function$;