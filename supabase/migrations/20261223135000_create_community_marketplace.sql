-- Community marketplace: isolated tables, atomic wallet charges, and owner-scoped image storage.
create table if not exists private.mm_market_ads (
  id bigint generated always as identity primary key,
  owner_user_id uuid not null references auth.users(id) on delete cascade,
  description text not null check (char_length(description) between 1 and 1500),
  image_path text not null,
  channel_url text,
  group_url text,
  status text not null default 'active' check (status in ('active','expired')),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  bumped_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null default (clock_timestamp() + interval '7 days')
);

create index if not exists mm_market_ads_active_order_idx
  on private.mm_market_ads (status, bumped_at desc, id desc);
create index if not exists mm_market_ads_owner_idx
  on private.mm_market_ads (owner_user_id, status, bumped_at desc);

create table if not exists private.mm_market_votes (
  ad_id bigint not null references private.mm_market_ads(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  vote smallint not null check (vote in (-1, 1)),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  primary key (ad_id, user_id)
);

create table if not exists private.mm_market_transactions (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  request_id uuid not null,
  request_fingerprint text not null,
  action text not null check (action in ('publish','bump','restore')),
  ad_id bigint references private.mm_market_ads(id) on delete set null,
  amount bigint not null check (amount > 0),
  balance_after bigint not null check (balance_after >= 0),
  created_at timestamptz not null default clock_timestamp(),
  unique (user_id, request_id)
);

create table if not exists private.mm_market_image_cleanup (
  object_path text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default clock_timestamp()
);

alter table private.mm_market_ads enable row level security;
alter table private.mm_market_votes enable row level security;
alter table private.mm_market_transactions enable row level security;
alter table private.mm_market_image_cleanup enable row level security;

revoke all on private.mm_market_ads, private.mm_market_votes,
  private.mm_market_transactions, private.mm_market_image_cleanup
  from public, anon, authenticated;
revoke all on all sequences in schema private from public, anon, authenticated;

alter table private.mm_store_coin_ledger
  drop constraint if exists mm_store_coin_ledger_entry_type_check;
alter table private.mm_store_coin_ledger
  add constraint mm_store_coin_ledger_entry_type_check
  check (entry_type = any (array[
    'daily_reward','gift_code_create','gift_code_redeem','gift_code_expired_burn',
    'admin_credit','owner_adjustment','owner_player_zero',
    'market_ad_publish','market_ad_bump'
  ]));

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'mm-market-images',
  'mm-market-images',
  true,
  5242880,
  array['image/jpeg','image/png','image/webp','image/gif']
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists mm_market_images_public_read on storage.objects;
create policy mm_market_images_public_read
on storage.objects for select
to anon, authenticated
using (bucket_id = 'mm-market-images');

drop policy if exists mm_market_images_owner_insert on storage.objects;
create policy mm_market_images_owner_insert
on storage.objects for insert
to authenticated
with check (
  bucket_id = 'mm-market-images'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists mm_market_images_owner_update on storage.objects;
create policy mm_market_images_owner_update
on storage.objects for update
to authenticated
using (
  bucket_id = 'mm-market-images'
  and (storage.foldername(name))[1] = auth.uid()::text
)
with check (
  bucket_id = 'mm-market-images'
  and (storage.foldername(name))[1] = auth.uid()::text
);

drop policy if exists mm_market_images_owner_delete on storage.objects;
create policy mm_market_images_owner_delete
on storage.objects for delete
to authenticated
using (
  bucket_id = 'mm-market-images'
  and (storage.foldername(name))[1] = auth.uid()::text
);

create or replace function private.mm_market_valid_channel_url(p_url text)
returns boolean
language sql
immutable
set search_path = ''
as $function$
  select p_url is null or (
    pg_catalog.length(p_url) <= 500
    and p_url ~ '^https://(www\.)?rubika\.ir/[A-Za-z0-9_./-]+/?$'
    and p_url not like '%/joing/%'
    and p_url not like '%/joinc/%'
  );
$function$;

create or replace function private.mm_market_valid_group_url(p_url text)
returns boolean
language sql
immutable
set search_path = ''
as $function$
  select p_url is null or (
    pg_catalog.length(p_url) <= 1000
    and p_url ~ '^https://[^[:space:]]+$'
    and p_url !~ '^https://[^/]*@'
  );
$function$;

create or replace function private.mm_market_cleanup_expired_ads()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_expired integer := 0;
  v_deleted integer := 0;
begin
  update private.mm_market_ads
  set status = 'expired',
      updated_at = pg_catalog.clock_timestamp()
  where status = 'active'
    and expires_at <= pg_catalog.clock_timestamp();
  get diagnostics v_expired = row_count;

  insert into private.mm_market_image_cleanup(object_path, user_id)
  select a.image_path, a.owner_user_id
  from private.mm_market_ads a
  where a.status = 'expired'
    and a.expires_at + interval '7 days' <= pg_catalog.clock_timestamp()
  on conflict (object_path) do nothing;

  delete from private.mm_market_ads
  where status = 'expired'
    and expires_at + interval '7 days' <= pg_catalog.clock_timestamp();
  get diagnostics v_deleted = row_count;

  return pg_catalog.jsonb_build_object('expired',v_expired,'deleted',v_deleted);
end
$function$;

create or replace function private.mm_market_get_ads(p_limit integer default 40, p_offset integer default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_rows jsonb;
  v_limit integer := greatest(1, least(coalesce(p_limit,40),60));
  v_offset integer := greatest(0, least(coalesce(p_offset,0),1000));
begin
  if v_uid is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  perform private.mm_market_cleanup_expired_ads();

  select coalesce(
    pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'id',q.id,
        'player_id',q.player_id,
        'description',q.description,
        'image_path',q.image_path,
        'channel_url',q.channel_url,
        'group_url',q.group_url,
        'created_at',q.created_at,
        'updated_at',q.updated_at,
        'bumped_at',q.bumped_at,
        'expires_at',q.expires_at,
        'likes',q.likes,
        'dislikes',q.dislikes,
        'my_vote',q.my_vote,
        'is_mine',q.is_mine
      ) order by q.rank_time desc, q.bumped_at desc, q.id desc
    ),
    '[]'::jsonb
  )
  into v_rows
  from (
    select a.id,p.player_id,a.description,a.image_path,a.channel_url,a.group_url,
      a.created_at,a.updated_at,a.bumped_at,a.expires_at,
      coalesce(v.likes,0)::integer as likes,
      coalesce(v.dislikes,0)::integer as dislikes,
      coalesce(v.net_votes,0)::integer as net_votes,
      coalesce(mv.vote,0)::integer as my_vote,
      (a.owner_user_id=v_uid) as is_mine,
      a.bumped_at + pg_catalog.make_interval(mins => greatest(-360,least(360,coalesce(v.net_votes,0)*15))::integer) as rank_time
    from private.mm_market_ads a
    left join private.mm_player_ids p on p.user_id=a.owner_user_id
    left join lateral (
      select count(*) filter (where vote=1) as likes,
             count(*) filter (where vote=-1) as dislikes,
             count(*) filter (where vote=1)-count(*) filter (where vote=-1) as net_votes
      from private.mm_market_votes x where x.ad_id=a.id
    ) v on true
    left join private.mm_market_votes mv on mv.ad_id=a.id and mv.user_id=v_uid
    where a.status='active' and a.expires_at>pg_catalog.clock_timestamp()
    order by rank_time desc,a.bumped_at desc,a.id desc
    limit v_limit offset v_offset
  ) q;

  return v_rows;
end
$function$;

create or replace function private.mm_market_get_my_ads()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_rows jsonb;
begin
  if v_uid is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  perform private.mm_market_cleanup_expired_ads();

  select coalesce(
    pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'id',q.id,'player_id',q.player_id,'description',q.description,
        'image_path',q.image_path,'channel_url',q.channel_url,'group_url',q.group_url,
        'created_at',q.created_at,'updated_at',q.updated_at,'bumped_at',q.bumped_at,
        'expires_at',q.expires_at,'restore_until',q.restore_until,
        'likes',q.likes,'dislikes',q.dislikes,'my_vote',q.my_vote,
        'status',q.status,'is_mine',true
      ) order by case when q.status='active' then 0 else 1 end,
        q.bumped_at desc,q.id desc
    ),
    '[]'::jsonb
  )
  into v_rows
  from (
    select a.id,p.player_id,a.description,a.image_path,a.channel_url,a.group_url,
      a.created_at,a.updated_at,a.bumped_at,a.expires_at,
      a.expires_at+interval '7 days' as restore_until,a.status,
      coalesce(v.likes,0)::integer as likes,
      coalesce(v.dislikes,0)::integer as dislikes,
      coalesce(mv.vote,0)::integer as my_vote
    from private.mm_market_ads a
    left join private.mm_player_ids p on p.user_id=a.owner_user_id
    left join lateral (
      select count(*) filter (where vote=1) as likes,
             count(*) filter (where vote=-1) as dislikes
      from private.mm_market_votes x where x.ad_id=a.id
    ) v on true
    left join private.mm_market_votes mv on mv.ad_id=a.id and mv.user_id=v_uid
    where a.owner_user_id=v_uid
      and (a.status='active' or (a.status='expired' and a.expires_at+interval '7 days'>pg_catalog.clock_timestamp()))
  ) q;

  return v_rows;
end
$function$;

create or replace function private.mm_market_create_ad(
  p_description text,p_image_path text,p_channel_url text,p_group_url text,p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid:=auth.uid();
  v_now timestamptz:=pg_catalog.clock_timestamp();
  v_balance bigint;
  v_new_balance bigint;
  v_ad_id bigint;
  v_existing private.mm_market_transactions%rowtype;
  v_fingerprint text;
  v_fee bigint:=40000000;
begin
  if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
  if p_request_id is null then raise exception 'request_id_required' using errcode='22023'; end if;
  if p_description is null or pg_catalog.char_length(pg_catalog.btrim(p_description))<1
     or pg_catalog.char_length(p_description)>1500 then
    raise exception 'invalid_market_description' using errcode='22023';
  end if;
  if p_image_path is null or p_image_path not like v_uid::text||'/%'
     or not exists(select 1 from storage.objects o where o.bucket_id='mm-market-images' and o.name=p_image_path) then
    raise exception 'invalid_market_image' using errcode='22023';
  end if;
  if not private.mm_market_valid_channel_url(p_channel_url) then
    raise exception 'invalid_market_channel_url' using errcode='22023';
  end if;
  if not private.mm_market_valid_group_url(p_group_url) then
    raise exception 'invalid_market_group_url' using errcode='22023';
  end if;
  v_fingerprint:=pg_catalog.md5(pg_catalog.concat_ws('|','publish',p_description,p_image_path,coalesce(p_channel_url,''),coalesce(p_group_url,'')));

  insert into private.mm_wallets(user_id) values(v_uid) on conflict(user_id) do nothing;
  select balance into v_balance from private.mm_wallets where user_id=v_uid for update;

  select * into v_existing from private.mm_market_transactions
  where user_id=v_uid and request_id=p_request_id;
  if found then
    if v_existing.request_fingerprint<>v_fingerprint then raise exception 'request_id_conflict' using errcode='22023'; end if;
    return pg_catalog.jsonb_build_object('success',true,'replayed',true,'ad_id',v_existing.ad_id,'balance',v_existing.balance_after,'cost',v_existing.amount);
  end if;

  if v_balance<v_fee then raise exception 'insufficient_coins' using errcode='22003'; end if;

  insert into private.mm_market_ads(owner_user_id,description,image_path,channel_url,group_url,created_at,updated_at,bumped_at,expires_at)
  values(v_uid,pg_catalog.btrim(p_description),p_image_path,p_channel_url,p_group_url,v_now,v_now,v_now,v_now+interval '7 days')
  returning id into v_ad_id;

  update private.mm_wallets set balance=balance-v_fee,updated_at=v_now
  where user_id=v_uid returning balance into v_new_balance;

  insert into private.mm_store_coin_ledger(user_id,delta,entry_type,reference_id,balance_after,created_at)
  values(v_uid,-v_fee,'market_ad_publish',v_ad_id,v_new_balance,v_now);

  insert into private.mm_market_transactions(user_id,request_id,request_fingerprint,action,ad_id,amount,balance_after,created_at)
  values(v_uid,p_request_id,v_fingerprint,'publish',v_ad_id,v_fee,v_new_balance,v_now);

  return pg_catalog.jsonb_build_object('success',true,'replayed',false,'ad_id',v_ad_id,'balance',v_new_balance,'cost',v_fee,'expires_at',v_now+interval '7 days');
end
$function$;

create or replace function private.mm_market_update_ad(
  p_ad_id bigint,p_description text,p_image_path text,p_channel_url text,p_group_url text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid:=auth.uid();
  v_old_path text;
begin
  if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
  if p_description is null or pg_catalog.char_length(pg_catalog.btrim(p_description))<1
     or pg_catalog.char_length(p_description)>1500 then raise exception 'invalid_market_description' using errcode='22023'; end if;
  if p_image_path is null or p_image_path not like v_uid::text||'/%'
     or not exists(select 1 from storage.objects o where o.bucket_id='mm-market-images' and o.name=p_image_path) then
    raise exception 'invalid_market_image' using errcode='22023';
  end if;
  if not private.mm_market_valid_channel_url(p_channel_url) then raise exception 'invalid_market_channel_url' using errcode='22023'; end if;
  if not private.mm_market_valid_group_url(p_group_url) then raise exception 'invalid_market_group_url' using errcode='22023'; end if;

  select image_path into v_old_path from private.mm_market_ads
  where id=p_ad_id and owner_user_id=v_uid
    and (status='active' or (status='expired' and expires_at+interval '7 days'>pg_catalog.clock_timestamp()))
  for update;
  if not found then raise exception 'market_ad_not_found' using errcode='P0002'; end if;

  update private.mm_market_ads
  set description=pg_catalog.btrim(p_description),
      image_path=p_image_path,
      channel_url=p_channel_url,
      group_url=p_group_url,
      updated_at=pg_catalog.clock_timestamp()
  where id=p_ad_id and owner_user_id=v_uid;

  if v_old_path is distinct from p_image_path then
    insert into private.mm_market_image_cleanup(object_path,user_id)
    values(v_old_path,v_uid) on conflict(object_path) do nothing;
  end if;

  return pg_catalog.jsonb_build_object('success',true,'ad_id',p_ad_id);
end
$function$;

create or replace function private.mm_market_delete_ad(p_ad_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid:=auth.uid();
  v_path text;
begin
  if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
  select image_path into v_path from private.mm_market_ads
  where id=p_ad_id and owner_user_id=v_uid
  for update;
  if not found then raise exception 'market_ad_not_found' using errcode='P0002'; end if;

  insert into private.mm_market_image_cleanup(object_path,user_id)
  values(v_path,v_uid) on conflict(object_path) do nothing;

  delete from private.mm_market_ads where id=p_ad_id and owner_user_id=v_uid;
  return pg_catalog.jsonb_build_object('success',true,'ad_id',p_ad_id,'image_path',v_path);
end
$function$;

create or replace function private.mm_market_vote_ad(p_ad_id bigint,p_vote smallint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid:=auth.uid();
  v_current smallint;
  v_new smallint;
begin
  if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
  if p_vote not in (-1,1) then raise exception 'invalid_market_vote' using errcode='22023'; end if;
  if not exists(select 1 from private.mm_market_ads where id=p_ad_id and status='active' and expires_at>pg_catalog.clock_timestamp()) then
    raise exception 'market_ad_not_found' using errcode='P0002';
  end if;

  select vote into v_current from private.mm_market_votes where ad_id=p_ad_id and user_id=v_uid for update;
  if not found then
    insert into private.mm_market_votes(ad_id,user_id,vote) values(p_ad_id,v_uid,p_vote);
    v_new:=p_vote;
  elsif v_current=p_vote then
    delete from private.mm_market_votes where ad_id=p_ad_id and user_id=v_uid;
    v_new:=0;
  else
    update private.mm_market_votes set vote=p_vote,updated_at=pg_catalog.clock_timestamp()
    where ad_id=p_ad_id and user_id=v_uid;
    v_new:=p_vote;
  end if;
  return pg_catalog.jsonb_build_object('success',true,'ad_id',p_ad_id,'my_vote',v_new);
end
$function$;

create or replace function private.mm_market_bump_ad(p_ad_id bigint,p_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_uid uuid:=auth.uid();
  v_now timestamptz:=pg_catalog.clock_timestamp();
  v_balance bigint;
  v_new_balance bigint;
  v_ad private.mm_market_ads%rowtype;
  v_existing private.mm_market_transactions%rowtype;
  v_fingerprint text;
  v_action text;
  v_fee bigint:=20000000;
begin
  if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
  if p_request_id is null then raise exception 'request_id_required' using errcode='22023'; end if;
  v_fingerprint:=pg_catalog.md5(pg_catalog.concat_ws('|','bump',p_ad_id::text));

  insert into private.mm_wallets(user_id) values(v_uid) on conflict(user_id) do nothing;
  select balance into v_balance from private.mm_wallets where user_id=v_uid for update;

  select * into v_existing from private.mm_market_transactions
  where user_id=v_uid and request_id=p_request_id;
  if found then
    if v_existing.request_fingerprint<>v_fingerprint then raise exception 'request_id_conflict' using errcode='22023'; end if;
    return pg_catalog.jsonb_build_object('success',true,'replayed',true,'ad_id',v_existing.ad_id,'balance',v_existing.balance_after,'cost',v_existing.amount,'action',v_existing.action);
  end if;

  select * into v_ad from private.mm_market_ads
  where id=p_ad_id and owner_user_id=v_uid
  for update;
  if not found then raise exception 'market_ad_not_found' using errcode='P0002'; end if;

  if v_ad.status='active' and v_ad.expires_at>v_now then
    v_action:='bump';
  else
    if v_ad.status='active' then
      update private.mm_market_ads set status='expired',updated_at=v_now where id=p_ad_id;
      v_ad.status:='expired';
    end if;
    if v_ad.expires_at+interval '7 days'<=v_now then raise exception 'market_ad_restore_expired' using errcode='22023'; end if;
    v_action:='restore';
  end if;

  if v_balance<v_fee then raise exception 'insufficient_coins' using errcode='22003'; end if;

  update private.mm_market_ads
  set status='active',
      bumped_at=v_now,
      updated_at=v_now,
      expires_at=case when v_action='restore' then v_now+interval '7 days' else expires_at end
  where id=p_ad_id;

  update private.mm_wallets set balance=balance-v_fee,updated_at=v_now
  where user_id=v_uid returning balance into v_new_balance;

  insert into private.mm_store_coin_ledger(user_id,delta,entry_type,reference_id,balance_after,created_at)
  values(v_uid,-v_fee,'market_ad_bump',p_ad_id,v_new_balance,v_now);

  insert into private.mm_market_transactions(user_id,request_id,request_fingerprint,action,ad_id,amount,balance_after,created_at)
  values(v_uid,p_request_id,v_fingerprint,v_action,p_ad_id,v_fee,v_new_balance,v_now);

  return pg_catalog.jsonb_build_object('success',true,'replayed',false,'action',v_action,'ad_id',p_ad_id,'balance',v_new_balance,'cost',v_fee);
end
$function$;

create or replace function private.mm_market_get_cleanup_paths()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare v_uid uuid:=auth.uid(); v_rows jsonb;
begin
  if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
  select coalesce(pg_catalog.jsonb_agg(object_path),'[]'::jsonb)
  into v_rows from private.mm_market_image_cleanup where user_id=v_uid;
  return v_rows;
end
$function$;

create or replace function private.mm_market_ack_cleanup_path(p_object_path text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare v_uid uuid:=auth.uid();
begin
  if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
  delete from private.mm_market_image_cleanup
  where user_id=v_uid and object_path=p_object_path;
  return pg_catalog.jsonb_build_object('success',true);
end
$function$;

-- Private implementation functions are only executable by authenticated users or the database owner.
revoke all on function private.mm_market_valid_channel_url(text) from public,anon,authenticated;
revoke all on function private.mm_market_valid_group_url(text) from public,anon,authenticated;
revoke all on function private.mm_market_cleanup_expired_ads() from public,anon,authenticated;
revoke all on function private.mm_market_get_ads(integer,integer) from public,anon,authenticated;
revoke all on function private.mm_market_get_my_ads() from public,anon,authenticated;
revoke all on function private.mm_market_create_ad(text,text,text,text,uuid) from public,anon,authenticated;
revoke all on function private.mm_market_update_ad(bigint,text,text,text,text) from public,anon,authenticated;
revoke all on function private.mm_market_delete_ad(bigint) from public,anon,authenticated;
revoke all on function private.mm_market_vote_ad(bigint,smallint) from public,anon,authenticated;
revoke all on function private.mm_market_bump_ad(bigint,uuid) from public,anon,authenticated;
revoke all on function private.mm_market_get_cleanup_paths() from public,anon,authenticated;
revoke all on function private.mm_market_ack_cleanup_path(text) from public,anon,authenticated;

grant execute on function private.mm_market_get_ads(integer,integer) to authenticated;
grant execute on function private.mm_market_get_my_ads() to authenticated;
grant execute on function private.mm_market_create_ad(text,text,text,text,uuid) to authenticated;
grant execute on function private.mm_market_update_ad(bigint,text,text,text,text) to authenticated;
grant execute on function private.mm_market_delete_ad(bigint) to authenticated;
grant execute on function private.mm_market_vote_ad(bigint,smallint) to authenticated;
grant execute on function private.mm_market_bump_ad(bigint,uuid) to authenticated;
grant execute on function private.mm_market_get_cleanup_paths() to authenticated;
grant execute on function private.mm_market_ack_cleanup_path(text) to authenticated;

create or replace function public.mm_market_get_ads(p_limit integer default 40,p_offset integer default 0)
returns jsonb language sql set search_path=''
as $function$ select private.mm_market_get_ads(p_limit,p_offset); $function$;
create or replace function public.mm_market_get_my_ads()
returns jsonb language sql set search_path=''
as $function$ select private.mm_market_get_my_ads(); $function$;
create or replace function public.mm_market_create_ad(p_description text,p_image_path text,p_channel_url text,p_group_url text,p_request_id uuid)
returns jsonb language sql set search_path=''
as $function$ select private.mm_market_create_ad(p_description,p_image_path,p_channel_url,p_group_url,p_request_id); $function$;
create or replace function public.mm_market_update_ad(p_ad_id bigint,p_description text,p_image_path text,p_channel_url text,p_group_url text)
returns jsonb language sql set search_path=''
as $function$ select private.mm_market_update_ad(p_ad_id,p_description,p_image_path,p_channel_url,p_group_url); $function$;
create or replace function public.mm_market_delete_ad(p_ad_id bigint)
returns jsonb language sql set search_path=''
as $function$ select private.mm_market_delete_ad(p_ad_id); $function$;
create or replace function public.mm_market_vote_ad(p_ad_id bigint,p_vote smallint)
returns jsonb language sql set search_path=''
as $function$ select private.mm_market_vote_ad(p_ad_id,p_vote); $function$;
create or replace function public.mm_market_bump_ad(p_ad_id bigint,p_request_id uuid)
returns jsonb language sql set search_path=''
as $function$ select private.mm_market_bump_ad(p_ad_id,p_request_id); $function$;
create or replace function public.mm_market_get_cleanup_paths()
returns jsonb language sql set search_path=''
as $function$ select private.mm_market_get_cleanup_paths(); $function$;
create or replace function public.mm_market_ack_cleanup_path(p_object_path text)
returns jsonb language sql set search_path=''
as $function$ select private.mm_market_ack_cleanup_path(p_object_path); $function$;

revoke all on function public.mm_market_get_ads(integer,integer) from public,anon;
revoke all on function public.mm_market_get_my_ads() from public,anon;
revoke all on function public.mm_market_create_ad(text,text,text,text,uuid) from public,anon;
revoke all on function public.mm_market_update_ad(bigint,text,text,text,text) from public,anon;
revoke all on function public.mm_market_delete_ad(bigint) from public,anon;
revoke all on function public.mm_market_vote_ad(bigint,smallint) from public,anon;
revoke all on function public.mm_market_bump_ad(bigint,uuid) from public,anon;
revoke all on function public.mm_market_get_cleanup_paths() from public,anon;
revoke all on function public.mm_market_ack_cleanup_path(text) from public,anon;

grant execute on function public.mm_market_get_ads(integer,integer) to authenticated;
grant execute on function public.mm_market_get_my_ads() to authenticated;
grant execute on function public.mm_market_create_ad(text,text,text,text,uuid) to authenticated;
grant execute on function public.mm_market_update_ad(bigint,text,text,text,text) to authenticated;
grant execute on function public.mm_market_delete_ad(bigint) to authenticated;
grant execute on function public.mm_market_vote_ad(bigint,smallint) to authenticated;
grant execute on function public.mm_market_bump_ad(bigint,uuid) to authenticated;
grant execute on function public.mm_market_get_cleanup_paths() to authenticated;
grant execute on function public.mm_market_ack_cleanup_path(text) to authenticated;
