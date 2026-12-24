-- Keep conversion amounts exact in JSON and keep exposed RPC wrappers invoker-security.
create or replace function private.mm_animal_conversion_list_requests()
returns jsonb language plpgsql security definer set search_path = ''
as $function$
declare
  v_actor uuid := auth.uid();
  v_owner constant uuid := 'c15a56c6-844f-4a3d-a667-7b13283a5856';
  v_result jsonb;
begin
  if v_actor is null then raise exception 'authentication_required' using errcode='28000'; end if;
  if v_actor=v_owner then
    select coalesce(pg_catalog.jsonb_agg(q.item order by q.pending_order,q.created_at desc),'[]'::jsonb) into v_result
    from (
      select pg_catalog.jsonb_build_object(
        'request_id',r.request_id,'mm_player_id',r.mm_player_id,'animal_player_id',r.animal_player_id,
        'balance_reserved',r.balance_reserved::text,'risk_score',r.risk_score,
        'credibility_score',r.credibility_score,'animal_coins_due',r.animal_coins_due::text,
        'animal_coins_paid',r.animal_coins_paid::text,'coins_refunded',r.coins_refunded::text,
        'status',r.status,'created_at',r.created_at,'admin_action_at',r.admin_action_at
      ) as item,r.created_at,case when r.status='pending' then 0 else 1 end as pending_order
      from private.mm_animal_conversion_requests r
      where r.created_at>=pg_catalog.now()-interval '90 days'
      order by case when r.status='pending' then 0 else 1 end,r.created_at desc limit 100
    ) q;
  else
    select coalesce(pg_catalog.jsonb_agg(q.item order by q.created_at desc),'[]'::jsonb) into v_result
    from (
      select pg_catalog.jsonb_build_object(
        'request_id',r.request_id,'animal_player_id',r.animal_player_id,
        'status',r.status,'created_at',r.created_at,'admin_action_at',r.admin_action_at
      ) as item,r.created_at
      from private.mm_animal_conversion_requests r where r.user_id=v_actor
      order by r.created_at desc limit 4
    ) q;
  end if;
  return v_result;
end;
$function$;

grant execute on function private.mm_animal_conversion_request(text,uuid) to authenticated;
grant execute on function private.mm_animal_conversion_list_requests() to authenticated;
grant execute on function private.mm_animal_conversion_admin_action(uuid,text) to authenticated;

alter function public.mm_animal_conversion_request(text,uuid) security invoker;
alter function public.mm_animal_conversion_list_requests() security invoker;
alter function public.mm_animal_conversion_admin_action(uuid,text) security invoker;

revoke all on function public.mm_animal_conversion_request(text,uuid) from public,anon;
revoke all on function public.mm_animal_conversion_list_requests() from public,anon;
revoke all on function public.mm_animal_conversion_admin_action(uuid,text) from public,anon;
grant execute on function public.mm_animal_conversion_request(text,uuid) to authenticated;
grant execute on function public.mm_animal_conversion_list_requests() to authenticated;
grant execute on function public.mm_animal_conversion_admin_action(uuid,text) to authenticated;