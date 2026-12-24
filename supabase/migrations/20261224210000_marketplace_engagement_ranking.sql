-- Rank active marketplace posts using current likes, like rate, recent like velocity and recency.
-- Historical dislikes remain stored for audit/history but do not affect public ranking.
create index if not exists mm_market_votes_likes_recent_idx
  on private.mm_market_votes (ad_id, updated_at desc)
  where vote = 1;

create or replace function private.mm_market_get_ads(
  p_limit integer default 40,
  p_offset integer default 0
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_rows jsonb;
  v_limit integer := greatest(1, least(coalesce(p_limit, 40), 60));
  v_offset integer := greatest(0, least(coalesce(p_offset, 0), 1000));
begin
  if v_uid is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;

  perform private.mm_market_cleanup_expired_ads();

  select coalesce(
    pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'id', q.id,
        'player_id', q.player_id,
        'description', q.description,
        'image_path', q.image_path,
        'channel_url', q.channel_url,
        'group_url', q.group_url,
        'created_at', q.created_at,
        'updated_at', q.updated_at,
        'bumped_at', q.bumped_at,
        'expires_at', q.expires_at,
        'likes', q.likes,
        'dislikes', q.dislikes,
        'my_vote', q.my_vote,
        'is_mine', q.is_mine,
        'is_admin', (v_uid = 'c15a56c6-844f-4a3d-a667-7b13283a5856'::uuid),
        'views', q.views,
        'avatar_character_id', q.avatar_character_id,
        'avatar_colour', q.avatar_colour,
        'income_total', q.income_total,
        'income_claimable', case when q.is_mine then q.income_claimable else 0 end
      )
      order by q.rank_score desc, q.ranking_activity_at desc, q.id desc
    ),
    '[]'::jsonb
  )
  into v_rows
  from (
    select ranked.*
    from (
      select
        base.*,
        (
          50.0 * least(
            1.0,
            (base.likes + 1)::double precision / (base.views + 20)::double precision
          )
          + 30.0 * least(
            1.0,
            pg_catalog.ln(1.0 + base.recent_likes::double precision) / pg_catalog.ln(11.0)
          )
          + 20.0 * pg_catalog.exp(
            -greatest(
              0.0,
              extract(epoch from (v_now - base.ranking_activity_at))::double precision / 3600.0
            ) / 72.0
          )
        ) as rank_score
      from (
        select
          a.id,
          p.player_id,
          a.description,
          a.image_path,
          a.channel_url,
          a.group_url,
          a.created_at,
          a.updated_at,
          a.bumped_at,
          a.expires_at,
          greatest(a.created_at, a.bumped_at) as ranking_activity_at,
          coalesce(v.likes, 0)::integer as likes,
          coalesce(v.dislikes, 0)::integer as dislikes,
          coalesce(v.recent_likes, 0)::integer as recent_likes,
          coalesce(mv.vote, 0)::integer as my_vote,
          (a.owner_user_id = v_uid) as is_mine,
          coalesce(vc.views, 0)::bigint as views,
          coalesce(av.selected_character_id, 'robot') as avatar_character_id,
          coalesce(av.selected_colour, 'blue') as avatar_colour,
          coalesce(ir.income_total, 0)::bigint as income_total,
          coalesce(ir.income_claimable, 0)::bigint as income_claimable
        from private.mm_market_ads a
        left join private.mm_player_ids p on p.user_id = a.owner_user_id
        left join private.mm_player_avatar_state av on av.user_id = a.owner_user_id
        left join lateral (
          select
            count(*) filter (where x.vote = 1) as likes,
            count(*) filter (where x.vote = -1) as dislikes,
            count(*) filter (
              where x.vote = 1
                and x.updated_at >= v_now - interval '24 hours'
            ) as recent_likes
          from private.mm_market_votes x
          where x.ad_id = a.id
        ) v on true
        left join private.mm_market_votes mv
          on mv.ad_id = a.id and mv.user_id = v_uid
        left join lateral (
          select count(*)::bigint as views
          from private.mm_market_ad_views x
          where x.ad_id = a.id
        ) vc on true
        left join lateral (
          select
            coalesce(sum(r.reward_amount) filter (where r.eligible), 0)::bigint as income_total,
            coalesce(sum(r.reward_amount) filter (where r.eligible and r.claimed_at is null), 0)::bigint as income_claimable
          from private.mm_market_post_like_rewards r
          where r.ad_id = a.id and r.owner_user_id = a.owner_user_id
        ) ir on true
        where a.status = 'active'
          and a.expires_at > v_now
      ) base
    ) ranked
    order by ranked.rank_score desc, ranked.ranking_activity_at desc, ranked.id desc
    limit v_limit offset v_offset
  ) q;

  return v_rows;
end
$function$;
