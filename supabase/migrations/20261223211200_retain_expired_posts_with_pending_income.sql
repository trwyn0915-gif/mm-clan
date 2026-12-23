create or replace function private.mm_market_cleanup_expired_ads()
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_expired integer:=0; v_deleted integer:=0;
begin
 update private.mm_market_ads
 set status='expired',updated_at=pg_catalog.clock_timestamp()
 where status='active' and expires_at<=pg_catalog.clock_timestamp();
 get diagnostics v_expired=row_count;

 insert into private.mm_market_image_cleanup(object_path,user_id)
 select a.image_path,a.owner_user_id
 from private.mm_market_ads a
 where a.status='expired'
   and a.expires_at+interval '7 days'<=pg_catalog.clock_timestamp()
   and not exists(
     select 1 from private.mm_market_post_like_rewards r
     where r.ad_id=a.id and r.owner_user_id=a.owner_user_id
       and r.eligible and r.reward_amount>0 and r.claimed_at is null
   )
 on conflict(object_path) do nothing;

 delete from private.mm_market_ads a
 where a.status='expired'
   and a.expires_at+interval '7 days'<=pg_catalog.clock_timestamp()
   and not exists(
     select 1 from private.mm_market_post_like_rewards r
     where r.ad_id=a.id and r.owner_user_id=a.owner_user_id
       and r.eligible and r.reward_amount>0 and r.claimed_at is null
   );
 get diagnostics v_deleted=row_count;
 return pg_catalog.jsonb_build_object('expired',v_expired,'deleted',v_deleted);
end
$function$;