-- Disable new marketplace dislikes without modifying historical votes or rewards.
create or replace function public.mm_market_vote_ad(
  p_ad_id bigint,
  p_vote smallint,
  p_request_id uuid
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $function$
begin
  if p_vote is distinct from 1 then
    raise exception 'market_dislikes_disabled'
      using errcode = '22023';
  end if;

  return private.mm_market_vote_ad(p_ad_id, p_vote, p_request_id);
end
$function$;

revoke all on function public.mm_market_vote_ad(bigint,smallint,uuid)
  from public, anon;
grant execute on function public.mm_market_vote_ad(bigint,smallint,uuid)
  to authenticated;
