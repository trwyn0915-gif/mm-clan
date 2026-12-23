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
  where a.owner_user_id=v_uid and (
    a.status='active'
    or (a.status='expired' and a.expires_at+interval '7 days'>pg_catalog.clock_timestamp())
    or coalesce(ir.income_claimable,0)>0
  )
 ) q;
 return v_rows;
end
$function$;