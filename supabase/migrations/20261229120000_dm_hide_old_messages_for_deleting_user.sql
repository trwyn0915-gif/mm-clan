-- Keep conversation deletion local to the deleting participant while hiding pre-delete history.
create table if not exists private.mm_dm_conversation_hidden (
  user_id uuid not null references auth.users(id) on delete cascade,
  conversation_id uuid not null references private.mm_dm_conversations(id) on delete cascade,
  hidden_at timestamptz not null default pg_catalog.clock_timestamp(),
  primary key (user_id, conversation_id)
);

alter table private.mm_dm_conversation_hidden enable row level security;
revoke all on table private.mm_dm_conversation_hidden from public, anon, authenticated;

create or replace function private.mm_dm_list_messages(
  p_conversation_id uuid,
  p_limit integer default 50
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare
  v_uid uuid:=auth.uid();
  v_rows jsonb;
  v_hidden_at timestamptz;
begin
  if v_uid is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  if p_conversation_id is null then
    raise exception 'invalid_conversation' using errcode='22023';
  end if;
  if not exists(
    select 1 from private.mm_dm_conversations c
    where c.id=p_conversation_id and (c.user_low=v_uid or c.user_high=v_uid)
  ) then
    raise exception 'conversation_not_found' using errcode='P0002';
  end if;
  if exists(
    select 1
    from private.mm_dm_conversations c
    where c.id=p_conversation_id
      and exists(
        select 1 from private.mm_dm_blocks b
        where (b.blocker_user_id=v_uid and b.blocked_user_id=case when c.user_low=v_uid then c.user_high else c.user_low end)
           or (b.blocker_user_id=case when c.user_low=v_uid then c.user_high else c.user_low end and b.blocked_user_id=v_uid)
      )
  ) then
    raise exception 'messaging_blocked' using errcode='42501';
  end if;

  select h.hidden_at into v_hidden_at
  from private.mm_dm_conversation_hidden h
  where h.user_id=v_uid and h.conversation_id=p_conversation_id;

  update private.mm_dm_messages
  set read_at=pg_catalog.clock_timestamp()
  where conversation_id=p_conversation_id
    and sender_user_id<>v_uid
    and read_at is null
    and (v_hidden_at is null or created_at>v_hidden_at);

  select coalesce(
    pg_catalog.jsonb_agg(
      pg_catalog.jsonb_build_object(
        'id',m.id,
        'sender_player_id',ids.player_id,
        'body',m.body,
        'created_at',m.created_at,
        'is_mine',(m.sender_user_id=v_uid),
        'read_at',m.read_at
      ) order by m.id
    ),
    '[]'::jsonb
  ) into v_rows
  from (
    select *
    from private.mm_dm_messages
    where conversation_id=p_conversation_id
      and (v_hidden_at is null or created_at>v_hidden_at)
    order by id desc
    limit greatest(1,least(coalesce(p_limit,50),100))
  ) m
  join private.mm_player_ids ids on ids.user_id=m.sender_user_id;

  return v_rows;
end
$function$;

create or replace function public.mm_dm_list_messages(
  p_conversation_id uuid,
  p_limit integer default 50
)
returns jsonb
language sql
set search_path=''
as $function$
  select private.mm_dm_list_messages(p_conversation_id,p_limit);
$function$;

revoke all on function private.mm_dm_list_messages(uuid,integer) from public,anon,authenticated;
grant execute on function private.mm_dm_list_messages(uuid,integer) to authenticated;
revoke all on function public.mm_dm_list_messages(uuid,integer) from public,anon;
grant execute on function public.mm_dm_list_messages(uuid,integer) to authenticated;
