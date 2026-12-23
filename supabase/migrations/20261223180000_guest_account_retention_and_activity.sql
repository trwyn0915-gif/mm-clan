-- Track server-verified activity for anonymous guest accounts and remove only
-- genuinely inactive guest accounts after 30 days. Linked accounts are excluded.
create table if not exists private.mm_guest_activity (
  user_id uuid primary key references auth.users(id) on delete cascade,
  last_activity_at timestamptz not null default pg_catalog.clock_timestamp()
);

alter table private.mm_guest_activity enable row level security;
revoke all on table private.mm_guest_activity from public, anon, authenticated;

create index if not exists mm_guest_activity_last_activity_idx
  on private.mm_guest_activity(last_activity_at);

create or replace function private.mm_sync_guest_activity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.is_anonymous is true then
    insert into private.mm_guest_activity(user_id, last_activity_at)
    values (
      new.id,
      greatest(
        coalesce(new.created_at, pg_catalog.clock_timestamp()),
        coalesce(new.last_sign_in_at, new.created_at, pg_catalog.clock_timestamp())
      )
    )
    on conflict (user_id) do update
      set last_activity_at = greatest(
        private.mm_guest_activity.last_activity_at,
        excluded.last_activity_at
      );
  else
    delete from private.mm_guest_activity where user_id = new.id;
  end if;
  return new;
end
$function$;

revoke all on function private.mm_sync_guest_activity() from public, anon, authenticated;

drop trigger if exists mm_track_guest_activity on auth.users;
create trigger mm_track_guest_activity
after insert or update of is_anonymous on auth.users
for each row execute function private.mm_sync_guest_activity();

insert into private.mm_guest_activity(user_id, last_activity_at)
select
  u.id,
  greatest(
    coalesce(u.created_at, pg_catalog.clock_timestamp()),
    coalesce(u.last_sign_in_at, u.created_at, pg_catalog.clock_timestamp())
  )
from auth.users u
where u.is_anonymous is true
on conflict (user_id) do nothing;

create or replace function public.mm_touch_guest_activity()
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid := auth.uid();
  v_is_anonymous boolean;
begin
  if v_user_id is null then
    raise exception 'Authentication required';
  end if;

  select u.is_anonymous
    into v_is_anonymous
  from auth.users u
  where u.id = v_user_id;

  if v_is_anonymous is not true then
    return false;
  end if;

  insert into private.mm_guest_activity(user_id, last_activity_at)
  values (v_user_id, pg_catalog.clock_timestamp())
  on conflict (user_id) do update
    set last_activity_at = excluded.last_activity_at;

  return true;
end
$function$;

revoke all on function public.mm_touch_guest_activity() from public, anon, authenticated;
grant execute on function public.mm_touch_guest_activity() to authenticated;

create or replace function private.mm_cleanup_inactive_guest_accounts()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user_id uuid;
  v_table record;
  v_deleted integer := 0;
begin
  for v_user_id in
    select u.id
    from auth.users u
    left join private.mm_guest_activity ga on ga.user_id = u.id
    where u.is_anonymous is true
      and greatest(
        coalesce(ga.last_activity_at, u.created_at),
        coalesce(u.last_sign_in_at, u.created_at)
      ) < pg_catalog.clock_timestamp() - interval '30 days'
      -- Preserve marketplace image cleanup and any still-published user ads.
      and not exists (
        select 1 from private.mm_market_ads ma where ma.owner_user_id = u.id
      )
      and not exists (
        select 1 from private.mm_market_image_cleanup mc where mc.user_id = u.id
      )
      -- Do not remove accounts managed by an external SCIM identity.
      and not exists (
        select 1 from auth.scim_users su where su.user_id = u.id
      )
    order by greatest(
      coalesce(ga.last_activity_at, u.created_at),
      coalesce(u.last_sign_in_at, u.created_at)
    )
    limit 100
    for update of u skip locked
  loop
    -- Gift-code redemption rows reference their creator's code without cascade.
    -- Codes older than the 30-day inactivity threshold are already expired.
    delete from private.mm_gift_redemptions r
    where r.gift_code_id in (
      select gc.id
      from private.mm_gift_codes gc
      where gc.creator_user_id = v_user_id
    );

    -- Remove unfinished Auth handoff state and every private row tied to this user.
    delete from auth.flow_state where user_id = v_user_id;

    -- This includes both sides of transfers and actor/target references in owner audit requests.
    for v_table in
      select
        c.relname as table_name,
        string_agg(
          pg_catalog.format('%I = $1', a.attname),
          ' OR ' order by a.attnum
        ) as predicate
      from pg_catalog.pg_class c
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
      join pg_catalog.pg_attribute a on a.attrelid = c.oid
      where n.nspname = 'private'
        and c.relkind in ('r', 'p')
        and a.attnum > 0
        and not a.attisdropped
        and a.attname in (
          'user_id',
          'owner_user_id',
          'creator_user_id',
          'sender_user_id',
          'recipient_user_id',
          'actor_user_id',
          'target_user_id'
        )
        and c.relname not in ('mm_guest_activity', 'mm_market_image_cleanup')
      group by c.relname
    loop
      execute pg_catalog.format(
        'delete from private.%I where %s',
        v_table.table_name,
        v_table.predicate
      ) using v_user_id;
    end loop;

    delete from auth.users
    where id = v_user_id
      and is_anonymous is true;

    if found then
      v_deleted := v_deleted + 1;
    end if;
  end loop;

  return pg_catalog.jsonb_build_object(
    'deleted_guest_accounts', v_deleted,
    'retention_days', 30
  );
end
$function$;

revoke all on function private.mm_cleanup_inactive_guest_accounts() from public, anon, authenticated;

create extension if not exists pg_cron with schema pg_catalog;

do $schedule$
declare
  v_job_id bigint;
begin
  for v_job_id in
    select jobid
    from cron.job
    where jobname = 'mm-cleanup-inactive-guest-accounts'
  loop
    perform cron.unschedule(v_job_id);
  end loop;

  perform cron.schedule(
    'mm-cleanup-inactive-guest-accounts',
    '20 4 * * *',
    'select private.mm_cleanup_inactive_guest_accounts();'
  );
end
$schedule$;
