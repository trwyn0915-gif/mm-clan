create table private.mm_market_post_dislike_effects (
  ad_id bigint not null references private.mm_market_ads(id) on delete cascade,
  owner_user_id uuid not null references auth.users(id) on delete cascade,
  disliker_user_id uuid not null references auth.users(id) on delete cascade,
  deducted_amount bigint not null default 0 check (deducted_amount >= 0 and deducted_amount <= 3600000),
  created_at timestamptz not null default pg_catalog.clock_timestamp(),
  primary key (ad_id, disliker_user_id),
  check (owner_user_id <> disliker_user_id)
);
create index mm_market_post_dislike_effects_owner_idx
  on private.mm_market_post_dislike_effects(owner_user_id, ad_id);
alter table private.mm_market_post_dislike_effects enable row level security;
revoke all on private.mm_market_post_dislike_effects from public, anon, authenticated;

-- Historical dislikes are grandfathered: no retroactive income deductions.
insert into private.mm_market_post_dislike_effects(ad_id,owner_user_id,disliker_user_id,deducted_amount)
select distinct d.ad_id,a.owner_user_id,d.user_id,0
from (
  select ad_id,user_id from private.mm_market_vote_requests where result_vote=-1 and ad_id is not null
  union
  select ad_id,user_id from private.mm_market_votes where vote=-1
) d
join private.mm_market_ads a on a.id=d.ad_id
where d.user_id<>a.owner_user_id
on conflict(ad_id,disliker_user_id) do nothing;

create or replace function private.mm_market_vote_ad(p_ad_id bigint,p_vote smallint,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_uid uuid:=auth.uid(); v_now timestamptz:=pg_catalog.clock_timestamp();
 v_current smallint; v_new smallint; v_owner uuid;
 v_existing private.mm_market_vote_requests%rowtype; v_fingerprint text;
 v_income_total bigint:=0; v_income_claimable bigint:=0;
 v_reward record; v_remaining bigint:=0; v_cut bigint:=0; v_dislike_deducted bigint:=0;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if p_request_id is null then raise exception 'request_id_required' using errcode='22023'; end if;
 if p_vote is null or p_vote not in (-1,1) then raise exception 'invalid_market_vote' using errcode='22023'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_uid::text||':'||p_request_id::text,0));
 v_fingerprint:=pg_catalog.md5(pg_catalog.jsonb_build_array('vote',p_ad_id,p_vote)::text);
 select * into v_existing from private.mm_market_vote_requests where user_id=v_uid and request_id=p_request_id;
 if found then
  if v_existing.request_fingerprint<>v_fingerprint then raise exception 'request_id_conflict' using errcode='22023'; end if;
  select coalesce(sum(reward_amount) filter(where eligible),0)::bigint,
         coalesce(sum(reward_amount) filter(where eligible and claimed_at is null),0)::bigint
  into v_income_total,v_income_claimable
  from private.mm_market_post_like_rewards
  where ad_id=v_existing.ad_id and owner_user_id=(select owner_user_id from private.mm_market_ads where id=v_existing.ad_id);
  return pg_catalog.jsonb_build_object('success',true,'replayed',true,'ad_id',v_existing.ad_id,
   'my_vote',v_existing.result_vote,'income_total',v_income_total,'income_claimable',v_income_claimable);
 end if;
 select owner_user_id into v_owner from private.mm_market_ads
 where id=p_ad_id and status='active' and expires_at>v_now for update;
 if not found then raise exception 'market_ad_not_found' using errcode='P0002'; end if;
 select vote into v_current from private.mm_market_votes where ad_id=p_ad_id and user_id=v_uid for update;
 if not found then
  insert into private.mm_market_votes(ad_id,user_id,vote) values(p_ad_id,v_uid,p_vote); v_new:=p_vote;
 elsif v_current=p_vote then
  delete from private.mm_market_votes where ad_id=p_ad_id and user_id=v_uid; v_new:=0;
 else
  update private.mm_market_votes set vote=p_vote,updated_at=v_now where ad_id=p_ad_id and user_id=v_uid; v_new:=p_vote;
 end if;

 if v_new=1 and v_current is distinct from 1 and v_uid<>v_owner then
  insert into private.mm_market_post_like_rewards(ad_id,owner_user_id,liker_user_id,reward_amount,eligible,created_at)
  values(p_ad_id,v_owner,v_uid,3200000,true,v_now) on conflict(ad_id,liker_user_id) do nothing;
 end if;

 if v_new=-1 and v_current is distinct from -1 and v_uid<>v_owner then
  insert into private.mm_market_post_dislike_effects(ad_id,owner_user_id,disliker_user_id,deducted_amount,created_at)
  values(p_ad_id,v_owner,v_uid,0,v_now)
  on conflict(ad_id,disliker_user_id) do nothing;
  if found then
   v_remaining:=3600000;
   for v_reward in
    select liker_user_id,reward_amount
    from private.mm_market_post_like_rewards
    where ad_id=p_ad_id and owner_user_id=v_owner
      and eligible and claimed_at is null and reward_amount>0
    order by created_at desc,liker_user_id
    for update
   loop
    exit when v_remaining<=0;
    v_cut:=least(v_remaining,v_reward.reward_amount);
    update private.mm_market_post_like_rewards
    set reward_amount=reward_amount-v_cut
    where ad_id=p_ad_id and liker_user_id=v_reward.liker_user_id
      and owner_user_id=v_owner and eligible and claimed_at is null;
    v_dislike_deducted:=v_dislike_deducted+v_cut;
    v_remaining:=v_remaining-v_cut;
   end loop;
   update private.mm_market_post_dislike_effects
   set deducted_amount=v_dislike_deducted
   where ad_id=p_ad_id and disliker_user_id=v_uid;
  end if;
 end if;

 insert into private.mm_market_vote_requests(user_id,request_id,request_fingerprint,ad_id,result_vote,created_at)
 values(v_uid,p_request_id,v_fingerprint,p_ad_id,v_new,v_now);
 select coalesce(sum(reward_amount) filter(where eligible),0)::bigint,
        coalesce(sum(reward_amount) filter(where eligible and claimed_at is null),0)::bigint
 into v_income_total,v_income_claimable
 from private.mm_market_post_like_rewards where ad_id=p_ad_id and owner_user_id=v_owner;
 return pg_catalog.jsonb_build_object('success',true,'replayed',false,'ad_id',p_ad_id,'my_vote',v_new,
  'income_total',v_income_total,'income_claimable',v_income_claimable);
end
$function$;

revoke all on function private.mm_market_vote_ad(bigint,smallint,uuid) from public,anon,authenticated;
grant execute on function private.mm_market_vote_ad(bigint,smallint,uuid) to authenticated;