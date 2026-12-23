-- One-time server-authoritative like rewards and owner-only post income claims.
create table private.mm_market_post_like_rewards (
  ad_id bigint not null,
  owner_user_id uuid not null references auth.users(id) on delete cascade,
  liker_user_id uuid not null,
  reward_amount bigint not null check (reward_amount >= 0),
  eligible boolean not null default true,
  created_at timestamptz not null default pg_catalog.clock_timestamp(),
  claimed_at timestamptz,
  claim_request_id uuid,
  primary key (ad_id, liker_user_id)
);
create index mm_market_post_like_rewards_owner_pending_idx
  on private.mm_market_post_like_rewards(owner_user_id, ad_id)
  where eligible and reward_amount > 0 and claimed_at is null;
alter table private.mm_market_post_like_rewards enable row level security;
revoke all on private.mm_market_post_like_rewards from public, anon, authenticated;

create table private.mm_market_post_income_claims (
  user_id uuid not null references auth.users(id) on delete cascade,
  request_id uuid not null,
  ad_id bigint not null,
  amount bigint not null check (amount > 0),
  balance_after bigint not null check (balance_after >= 0),
  created_at timestamptz not null default pg_catalog.clock_timestamp(),
  primary key (user_id, request_id)
);
alter table private.mm_market_post_income_claims enable row level security;
revoke all on private.mm_market_post_income_claims from public, anon, authenticated;

insert into private.mm_market_post_like_rewards(ad_id,owner_user_id,liker_user_id,reward_amount,eligible)
select v.ad_id,a.owner_user_id,v.user_id,0,false
from private.mm_market_votes v
join private.mm_market_ads a on a.id=v.ad_id
where v.vote=1 and v.user_id<>a.owner_user_id
on conflict(ad_id,liker_user_id) do nothing;

-- Also grandfather any earlier positive like recorded in the idempotency log.
insert into private.mm_market_post_like_rewards(ad_id,owner_user_id,liker_user_id,reward_amount,eligible)
select distinct r.ad_id,a.owner_user_id,r.user_id,0,false
from private.mm_market_vote_requests r
join private.mm_market_ads a on a.id=r.ad_id
where r.result_vote=1 and r.ad_id is not null and r.user_id<>a.owner_user_id
on conflict(ad_id,liker_user_id) do nothing;

alter table private.mm_store_coin_ledger drop constraint mm_store_coin_ledger_entry_type_check;
alter table private.mm_store_coin_ledger add constraint mm_store_coin_ledger_entry_type_check
check(entry_type=any(array[
'daily_reward','gift_code_create','gift_code_redeem','gift_code_expired_burn',
'admin_credit','owner_adjustment','owner_player_zero','mission_reward',
'market_ad_publish','market_ad_edit','market_ad_bump','market_post_like_income'
]::text[]));

create or replace function private.mm_market_vote_ad(p_ad_id bigint,p_vote smallint,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_uid uuid:=auth.uid(); v_now timestamptz:=pg_catalog.clock_timestamp();
 v_current smallint; v_new smallint; v_owner uuid;
 v_existing private.mm_market_vote_requests%rowtype; v_fingerprint text;
 v_income_total bigint:=0; v_income_claimable bigint:=0;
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

create or replace function private.mm_market_claim_post_income(p_ad_id bigint,p_request_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
 v_uid uuid:=auth.uid(); v_now timestamptz:=pg_catalog.clock_timestamp();
 v_owner uuid; v_balance bigint; v_new_balance bigint; v_amount bigint:=0;
 v_existing private.mm_market_post_income_claims%rowtype;
 v_income_total bigint:=0; v_income_claimable bigint:=0;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if p_request_id is null then raise exception 'request_id_required' using errcode='22023'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_uid::text||':post-income:'||p_request_id::text,0));
 select * into v_existing from private.mm_market_post_income_claims where user_id=v_uid and request_id=p_request_id;
 if found then
  if v_existing.ad_id<>p_ad_id then raise exception 'request_id_conflict' using errcode='22023'; end if;
  select coalesce(sum(reward_amount) filter(where eligible),0)::bigint,
         coalesce(sum(reward_amount) filter(where eligible and claimed_at is null),0)::bigint
  into v_income_total,v_income_claimable from private.mm_market_post_like_rewards
  where ad_id=p_ad_id and owner_user_id=v_uid;
  return pg_catalog.jsonb_build_object('success',true,'replayed',true,'amount',v_existing.amount,
   'balance',v_existing.balance_after,'income_total',v_income_total,'income_claimable',v_income_claimable);
 end if;
 insert into private.mm_wallets(user_id) values(v_uid) on conflict(user_id) do nothing;
 select balance into v_balance from private.mm_wallets where user_id=v_uid for update;
 select owner_user_id into v_owner from private.mm_market_ads where id=p_ad_id for update;
 if not found or v_owner<>v_uid then raise exception 'market_ad_not_found' using errcode='P0002'; end if;
 with claimed as (
  update private.mm_market_post_like_rewards set claimed_at=v_now,claim_request_id=p_request_id
  where ad_id=p_ad_id and owner_user_id=v_uid and eligible and reward_amount>0 and claimed_at is null
  returning reward_amount
 ) select coalesce(sum(reward_amount),0)::bigint into v_amount from claimed;
 if v_amount<=0 then raise exception 'market_post_income_empty' using errcode='22023'; end if;
 if v_balance::numeric+v_amount::numeric>9223372036854775807::numeric then
  raise exception 'wallet_balance_overflow' using errcode='22003';
 end if;
 v_new_balance:=v_balance+v_amount;
 update private.mm_wallets set balance=v_new_balance,updated_at=v_now where user_id=v_uid;
 insert into private.mm_store_coin_ledger(user_id,delta,entry_type,reference_id,balance_after,created_at)
 values(v_uid,v_amount,'market_post_like_income',p_ad_id,v_new_balance,v_now);
 insert into private.mm_market_post_income_claims(user_id,request_id,ad_id,amount,balance_after,created_at)
 values(v_uid,p_request_id,p_ad_id,v_amount,v_new_balance,v_now);
 select coalesce(sum(reward_amount) filter(where eligible),0)::bigint,
        coalesce(sum(reward_amount) filter(where eligible and claimed_at is null),0)::bigint
 into v_income_total,v_income_claimable from private.mm_market_post_like_rewards
 where ad_id=p_ad_id and owner_user_id=v_uid;
 return pg_catalog.jsonb_build_object('success',true,'replayed',false,'ad_id',p_ad_id,
  'amount',v_amount,'balance',v_new_balance,'income_total',v_income_total,'income_claimable',v_income_claimable);
end
$function$;

revoke all on function private.mm_market_vote_ad(bigint,smallint,uuid) from public,anon,authenticated;
grant execute on function private.mm_market_vote_ad(bigint,smallint,uuid) to authenticated;
revoke all on function private.mm_market_claim_post_income(bigint,uuid) from public,anon,authenticated;
grant execute on function private.mm_market_claim_post_income(bigint,uuid) to authenticated;
create or replace function public.mm_market_claim_post_income(p_ad_id bigint,p_request_id uuid)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_market_claim_post_income(p_ad_id,p_request_id); $function$;
revoke all on function public.mm_market_claim_post_income(bigint,uuid) from public,anon;
grant execute on function public.mm_market_claim_post_income(bigint,uuid) to authenticated;

create or replace function private.mm_market_get_ads(p_limit integer default 40,p_offset integer default 0)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_rows jsonb;
 v_limit integer:=greatest(1,least(coalesce(p_limit,40),60));
 v_offset integer:=greatest(0,least(coalesce(p_offset,0),1000));
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 perform private.mm_market_cleanup_expired_ads();
 select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'id',q.id,'player_id',q.player_id,'description',q.description,'image_path',q.image_path,
  'channel_url',q.channel_url,'group_url',q.group_url,'created_at',q.created_at,'updated_at',q.updated_at,
  'bumped_at',q.bumped_at,'expires_at',q.expires_at,'likes',q.likes,'dislikes',q.dislikes,
  'my_vote',q.my_vote,'is_mine',q.is_mine,'is_admin',(v_uid='c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid),
  'views',q.views,'avatar_character_id',q.avatar_character_id,'avatar_colour',q.avatar_colour,
  'income_total',q.income_total,'income_claimable',case when q.is_mine then q.income_claimable else 0 end
 ) order by q.rank_time desc,q.bumped_at desc,q.id desc),'[]'::jsonb) into v_rows
 from (
  select a.id,p.player_id,a.description,a.image_path,a.channel_url,a.group_url,a.created_at,a.updated_at,a.bumped_at,a.expires_at,
   coalesce(v.likes,0)::integer likes,coalesce(v.dislikes,0)::integer dislikes,
   coalesce(v.net_votes,0)::integer net_votes,coalesce(mv.vote,0)::integer my_vote,(a.owner_user_id=v_uid) is_mine,
   coalesce(vc.views,0)::bigint views,coalesce(av.selected_character_id,'robot') avatar_character_id,
   coalesce(av.selected_colour,'blue') avatar_colour,coalesce(ir.income_total,0)::bigint income_total,
   coalesce(ir.income_claimable,0)::bigint income_claimable,
   a.bumped_at+pg_catalog.make_interval(mins=>greatest(-360,least(360,coalesce(v.net_votes,0)*15))::integer) rank_time
  from private.mm_market_ads a
  left join private.mm_player_ids p on p.user_id=a.owner_user_id
  left join private.mm_player_avatar_state av on av.user_id=a.owner_user_id
  left join lateral(select count(*) filter(where vote=1) likes,count(*) filter(where vote=-1) dislikes,
    count(*) filter(where vote=1)-count(*) filter(where vote=-1) net_votes
    from private.mm_market_votes x where x.ad_id=a.id)v on true
  left join private.mm_market_votes mv on mv.ad_id=a.id and mv.user_id=v_uid
  left join lateral(select count(*)::bigint views from private.mm_market_ad_views x where x.ad_id=a.id)vc on true
  left join lateral(select coalesce(sum(reward_amount) filter(where eligible),0)::bigint income_total,
    coalesce(sum(reward_amount) filter(where eligible and claimed_at is null),0)::bigint income_claimable
    from private.mm_market_post_like_rewards r where r.ad_id=a.id and r.owner_user_id=a.owner_user_id)ir on true
  where a.status='active' and a.expires_at>pg_catalog.clock_timestamp()
  order by rank_time desc,a.bumped_at desc,a.id desc limit v_limit offset v_offset
 ) q;
 return v_rows;
end
$function$;

create or replace function private.mm_market_get_my_ads()
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_rows jsonb;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 perform private.mm_market_cleanup_expired_ads();
 select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
  'id',q.id,'player_id',q.player_id,'description',q.description,'image_path',q.image_path,
  'channel_url',q.channel_url,'group_url',q.group_url,'created_at',q.created_at,'updated_at',q.updated_at,
  'bumped_at',q.bumped_at,'expires_at',q.expires_at,'restore_until',q.restore_until,'likes',q.likes,
  'dislikes',q.dislikes,'my_vote',q.my_vote,'status',q.status,'is_mine',true,
  'is_admin',(v_uid='c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid),'views',q.views,
  'avatar_character_id',q.avatar_character_id,'avatar_colour',q.avatar_colour,
  'income_total',q.income_total,'income_claimable',q.income_claimable
 ) order by case when q.status='active' then 0 else 1 end,q.bumped_at desc,q.id desc),'[]'::jsonb) into v_rows
 from (
  select a.id,p.player_id,a.description,a.image_path,a.channel_url,a.group_url,a.created_at,a.updated_at,a.bumped_at,
   a.expires_at,a.expires_at+interval '7 days' restore_until,a.status,
   coalesce(v.likes,0)::integer likes,coalesce(v.dislikes,0)::integer dislikes,
   coalesce(mv.vote,0)::integer my_vote,coalesce(vc.views,0)::bigint views,
   coalesce(av.selected_character_id,'robot') avatar_character_id,coalesce(av.selected_colour,'blue') avatar_colour,
   coalesce(ir.income_total,0)::bigint income_total,coalesce(ir.income_claimable,0)::bigint income_claimable
  from private.mm_market_ads a
  left join private.mm_player_ids p on p.user_id=a.owner_user_id
  left join private.mm_player_avatar_state av on av.user_id=a.owner_user_id
  left join lateral(select count(*) filter(where vote=1) likes,count(*) filter(where vote=-1) dislikes
    from private.mm_market_votes x where x.ad_id=a.id)v on true
  left join private.mm_market_votes mv on mv.ad_id=a.id and mv.user_id=v_uid
  left join lateral(select count(*)::bigint views from private.mm_market_ad_views x where x.ad_id=a.id)vc on true
  left join lateral(select coalesce(sum(reward_amount) filter(where eligible),0)::bigint income_total,
    coalesce(sum(reward_amount) filter(where eligible and claimed_at is null),0)::bigint income_claimable
    from private.mm_market_post_like_rewards r where r.ad_id=a.id and r.owner_user_id=a.owner_user_id)ir on true
  where a.owner_user_id=v_uid and (a.status='active' or (a.status='expired' and a.expires_at+interval '7 days'>pg_catalog.clock_timestamp()))
 ) q;
 return v_rows;
end
$function$;

create or replace function private.mm_market_delete_ad(p_ad_id bigint)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_path text;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select image_path into v_path from private.mm_market_ads where id=p_ad_id and owner_user_id=v_uid for update;
 if not found then raise exception 'market_ad_not_found' using errcode='P0002'; end if;
 if exists(select 1 from private.mm_market_post_like_rewards where ad_id=p_ad_id and owner_user_id=v_uid
   and eligible and reward_amount>0 and claimed_at is null) then
  raise exception 'market_post_income_pending' using errcode='22023';
 end if;
 insert into private.mm_market_image_cleanup(object_path,user_id) values(v_path,v_uid) on conflict(object_path) do nothing;
 delete from private.mm_market_ads where id=p_ad_id and owner_user_id=v_uid;
 return pg_catalog.jsonb_build_object('success',true,'ad_id',p_ad_id,'image_path',v_path);
end
$function$;
