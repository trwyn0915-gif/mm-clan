create or replace function public.mm_buy_upgrade_with_clicks_idempotent(
  p_purchase_request_id uuid,
  p_upgrade_key text,
  p_request_ids uuid[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null then
    raise exception 'anonymous_session_required' using errcode = '28000';
  end if;

  return private.mm_buy_upgrade_with_clicks_idempotent(
    p_purchase_request_id,
    p_upgrade_key,
    p_request_ids
  );
end;
$function$;

revoke all on function public.mm_buy_upgrade_with_clicks_idempotent(uuid,text,uuid[]) from public, anon, authenticated;
grant execute on function public.mm_buy_upgrade_with_clicks_idempotent(uuid,text,uuid[]) to authenticated;
