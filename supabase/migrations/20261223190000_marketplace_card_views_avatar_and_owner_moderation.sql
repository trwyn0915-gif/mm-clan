-- Marketplace card identity, unique-view counts, and owner-only moderation.
create table if not exists private.mm_market_ad_views (
 ad_id bigint not null references private.mm_market_ads(id) on delete cascade,
 viewer_user_id uuid not null references auth.users(id) on delete cascade,
 viewed_at timestamptz not null default pg_catalog.clock_timestamp(),
 primary key(ad_id,viewer_user_id)
);
create index if not exists mm_market_ad_views_ad_idx on private.mm_market_ad_views(ad_id);
alter table private.mm_market_ad_views enable row level security;
revoke all on private.mm_market_ad_views from public,anon,authenticated;

create or replace function private.mm_market_record_ad_view(p_ad_id bigint)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_owner uuid; v_status text; v_expires timestamptz; v_count bigint;
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 select owner_user_id,status,expires_at into v_owner,v_status,v_expires from private.mm_market_ads where id=p_ad_id;
 if not found or v_status<>'active' or v_expires<=pg_catalog.clock_timestamp() then raise exception 'market_ad_not_found' using errcode='P0002'; end if;
 if v_owner is distinct from v_uid then insert into private.mm_market_ad_views(ad_id,viewer_user_id) values(p_ad_id,v_uid) on conflict(ad_id,viewer_user_id) do nothing; end if;
 select count(*) into v_count from private.mm_market_ad_views where ad_id=p_ad_id;
 return pg_catalog.jsonb_build_object('views',v_count);
end
$function$;
revoke all on function private.mm_market_record_ad_view(bigint) from public,anon,authenticated;
grant execute on function private.mm_market_record_ad_view(bigint) to authenticated;
create or replace function public.mm_market_record_ad_view(p_ad_id bigint)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_market_record_ad_view(p_ad_id); $function$;
revoke all on function public.mm_market_record_ad_view(bigint) from public,anon;
grant execute on function public.mm_market_record_ad_view(bigint) to authenticated;

create or replace function private.mm_market_admin_delete_ad(p_ad_id bigint)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_path text;
begin
 if v_uid is distinct from 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid then raise exception 'market_admin_required' using errcode='42501'; end if;
 select image_path into v_path from private.mm_market_ads where id=p_ad_id for update;
 if not found then raise exception 'market_ad_not_found' using errcode='P0002'; end if;
 insert into private.mm_market_image_cleanup(object_path,user_id) values(v_path,v_uid) on conflict(object_path) do nothing;
 delete from private.mm_market_ads where id=p_ad_id;
 return pg_catalog.jsonb_build_object('success',true,'ad_id',p_ad_id);
end
$function$;
revoke all on function private.mm_market_admin_delete_ad(bigint) from public,anon,authenticated;
grant execute on function private.mm_market_admin_delete_ad(bigint) to authenticated;
create or replace function public.mm_market_admin_delete_ad(p_ad_id bigint)
returns jsonb language sql security invoker set search_path=''
as $function$ select private.mm_market_admin_delete_ad(p_ad_id); $function$;
revoke all on function public.mm_market_admin_delete_ad(bigint) from public,anon;
grant execute on function public.mm_market_admin_delete_ad(bigint) to authenticated;
drop policy if exists mm_market_images_admin_delete on storage.objects;
create policy mm_market_images_admin_delete on storage.objects for delete to authenticated
using(bucket_id='mm-market-images' and auth.uid()='c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid);

create or replace function private.mm_market_get_ads(p_limit integer default 40,p_offset integer default 0)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=auth.uid(); v_rows jsonb; v_limit integer:=greatest(1,least(coalesce(p_limit,40),60)); v_offset integer:=greatest(0,least(coalesce(p_offset,0),1000));
begin
 if v_uid is null then raise exception 'authentication_required' using errcode='28000'; end if;
 perform private.mm_market_cleanup_expired_ads();
 select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
 'id',q.id,'player_id',q.player_id,'description',q.description,'image_path',q.image_path,'channel_url',q.channel_url,'group_url',q.group_url,
 'created_at',q.created_at,'updated_at',q.updated_at,'bumped_at',q.bumped_at,'expires_at',q.expires_at,
 'likes',q.likes,'dislikes',q.dislikes,'my_vote',q.my_vote,'is_mine',q.is_mine,'is_admin',(v_uid='c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid),
 'views',q.views,'avatar_character_id',q.avatar_character_id,'avatar_colour',q.avatar_colour
 ) order by q.rank_time desc,q.bumped_at desc,q.id desc),'[]'::jsonb) into v_rows
 from (
  select a.id,p.player_id,a.description,a.image_path,a.channel_url,a.group_url,a.created_at,a.updated_at,a.bumped_at,a.expires_at,
   coalesce(v.likes,0)::integer likes,coalesce(v.dislikes,0)::integer dislikes,coalesce(v.net_votes,0)::integer net_votes,coalesce(mv.vote,0)::integer my_vote,
   (a.owner_user_id=v_uid) is_mine,coalesce(vc.views,0)::bigint views,coalesce(av.selected_character_id,'robot') avatar_character_id,coalesce(av.selected_colour,'blue') avatar_colour,
   a.bumped_at+pg_catalog.make_interval(mins=>greatest(-360,least(360,coalesce(v.net_votes,0)*15))::integer) rank_time
  from private.mm_market_ads a left join private.mm_player_ids p on p.user_id=a.owner_user_id
  left join private.mm_player_avatar_state av on av.user_id=a.owner_user_id
  left join lateral(select count(*) filter(where vote=1) likes,count(*) filter(where vote=-1) dislikes,count(*) filter(where vote=1)-count(*) filter(where vote=-1) net_votes from private.mm_market_votes x where x.ad_id=a.id)v on true
  left join private.mm_market_votes mv on mv.ad_id=a.id and mv.user_id=v_uid
  left join lateral(select count(*)::bigint views from private.mm_market_ad_views x where x.ad_id=a.id)vc on true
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
 'id',q.id,'player_id',q.player_id,'description',q.description,'image_path',q.image_path,'channel_url',q.channel_url,'group_url',q.group_url,
 'created_at',q.created_at,'updated_at',q.updated_at,'bumped_at',q.bumped_at,'expires_at',q.expires_at,'restore_until',q.restore_until,
 'likes',q.likes,'dislikes',q.dislikes,'my_vote',q.my_vote,'status',q.status,'is_mine',true,'is_admin',(v_uid='c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid),
 'views',q.views,'avatar_character_id',q.avatar_character_id,'avatar_colour',q.avatar_colour
 ) order by case when q.status='active' then 0 else 1 end,q.bumped_at desc,q.id desc),'[]'::jsonb) into v_rows
 from (
  select a.id,p.player_id,a.description,a.image_path,a.channel_url,a.group_url,a.created_at,a.updated_at,a.bumped_at,a.expires_at,a.expires_at+interval '7 days' restore_until,a.status,
   coalesce(v.likes,0)::integer likes,coalesce(v.dislikes,0)::integer dislikes,coalesce(mv.vote,0)::integer my_vote,coalesce(vc.views,0)::bigint views,
   coalesce(av.selected_character_id,'robot') avatar_character_id,coalesce(av.selected_colour,'blue') avatar_colour
  from private.mm_market_ads a left join private.mm_player_ids p on p.user_id=a.owner_user_id
  left join private.mm_player_avatar_state av on av.user_id=a.owner_user_id
  left join lateral(select count(*) filter(where vote=1) likes,count(*) filter(where vote=-1) dislikes from private.mm_market_votes x where x.ad_id=a.id)v on true
  left join private.mm_market_votes mv on mv.ad_id=a.id and mv.user_id=v_uid
  left join lateral(select count(*)::bigint views from private.mm_market_ad_views x where x.ad_id=a.id)vc on true
  where a.owner_user_id=v_uid and (a.status='active' or (a.status='expired' and a.expires_at+interval '7 days'>pg_catalog.clock_timestamp()))
 ) q;
 return v_rows;
end
$function$;
revoke all on function private.mm_market_get_ads(integer,integer) from public,anon,authenticated;
revoke all on function private.mm_market_get_my_ads() from public,anon,authenticated;
grant execute on function private.mm_market_get_ads(integer,integer) to authenticated;
grant execute on function private.mm_market_get_my_ads() to authenticated;
