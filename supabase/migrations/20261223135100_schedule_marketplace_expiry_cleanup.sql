create extension if not exists pg_cron with schema pg_catalog;

do $schedule$
declare
  v_job_id bigint;
begin
  for v_job_id in
    select jobid from cron.job where jobname='mm-market-cleanup-expired-ads'
  loop
    perform cron.unschedule(v_job_id);
  end loop;

  perform cron.schedule(
    'mm-market-cleanup-expired-ads',
    '*/15 * * * *',
    'select private.mm_market_cleanup_expired_ads();'
  );
end
$schedule$;
