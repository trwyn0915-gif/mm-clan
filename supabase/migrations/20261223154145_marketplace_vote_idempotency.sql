-- Make like/dislike toggles idempotent across lost responses and client retries.

create table private.mm_market_vote_requests (
  user_id uuid not null references auth.users(id) on delete cascade,
  request_id uuid not null,
  request_fingerprint text not null,
  ad_id bigint references private.mm_market_ads(id) on delete set null,
  result_vote smallint not null check (result_vote in (-1, 0, 1)),
  created_at timestamptz not null default pg_catalog.clock_timestamp(),
  primary key (user_id, request_id)
);

alter table private.mm_market_vote_requests enable row level security;
revoke all on private.mm_market_vote_requests from public, anon, authenticated;

drop function if exists public.mm_market_vote_ad(bigint,smallint);
drop function if exists private.mm_market_vote_ad(bigint,smallint);

create function private.mm_market_vote_ad(
  p_ad_id bigint,
  p_vote smallint,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_current smallint;
  v_new smallint;
  v_existing private.mm_market_vote_requests%rowtype;
  v_fingerprint text;
begin
  if v_uid is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;
  if p_request_id is null then
    raise exception 'request_id_required' using errcode = '22023';
  end if;
  if p_vote is null or p_vote not in (-1, 1) then
    raise exception 'invalid_market_vote' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_uid::text || ':' || p_request_id::text, 0)
  );

  v_fingerprint := pg_catalog.md5(
    pg_catalog.jsonb_build_array('vote', p_ad_id, p_vote)::text
  );

  select *
  into v_existing
  from private.mm_market_vote_requests
  where user_id = v_uid
    and request_id = p_request_id;

  if found then
    if v_existing.request_fingerprint <> v_fingerprint then
      raise exception 'request_id_conflict' using errcode = '22023';
    end if;
    return pg_catalog.jsonb_build_object(
      'success', true,
      'replayed', true,
      'ad_id', v_existing.ad_id,
      'my_vote', v_existing.result_vote
    );
  end if;

  -- Serializes concurrent vote toggles for the same ad and prevents
  -- a delete/expiry race while the vote state is changed.
  perform 1
  from private.mm_market_ads
  where id = p_ad_id
    and status = 'active'
    and expires_at > v_now
  for update;

  if not found then
    raise exception 'market_ad_not_found' using errcode = 'P0002';
  end if;

  select vote
  into v_current
  from private.mm_market_votes
  where ad_id = p_ad_id
    and user_id = v_uid
  for update;

  if not found then
    insert into private.mm_market_votes(ad_id, user_id, vote)
    values (p_ad_id, v_uid, p_vote);
    v_new := p_vote;
  elsif v_current = p_vote then
    delete from private.mm_market_votes
    where ad_id = p_ad_id
      and user_id = v_uid;
    v_new := 0;
  else
    update private.mm_market_votes
    set vote = p_vote,
        updated_at = v_now
    where ad_id = p_ad_id
      and user_id = v_uid;
    v_new := p_vote;
  end if;

  insert into private.mm_market_vote_requests(
    user_id, request_id, request_fingerprint, ad_id, result_vote, created_at
  )
  values (
    v_uid, p_request_id, v_fingerprint, p_ad_id, v_new, v_now
  );

  return pg_catalog.jsonb_build_object(
    'success', true,
    'replayed', false,
    'ad_id', p_ad_id,
    'my_vote', v_new
  );
end
$function$;

revoke all on function private.mm_market_vote_ad(bigint,smallint,uuid)
  from public, anon, authenticated;
grant execute on function private.mm_market_vote_ad(bigint,smallint,uuid)
  to authenticated;

create function public.mm_market_vote_ad(
  p_ad_id bigint,
  p_vote smallint,
  p_request_id uuid
)
returns jsonb
language sql
security invoker
set search_path = ''
as $function$
  select private.mm_market_vote_ad(p_ad_id, p_vote, p_request_id);
$function$;

revoke all on function public.mm_market_vote_ad(bigint,smallint,uuid)
  from public, anon;
grant execute on function public.mm_market_vote_ad(bigint,smallint,uuid)
  to authenticated;
