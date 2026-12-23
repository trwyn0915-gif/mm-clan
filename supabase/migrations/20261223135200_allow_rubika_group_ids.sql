create or replace function private.mm_market_valid_group_url(p_url text)
returns boolean
language sql
immutable
set search_path = ''
as $function$
  select p_url is null or (
    pg_catalog.length(p_url) <= 1000
    and (
      p_url ~ '^https://[^[:space:]]+$'
      and p_url !~ '^https://[^/]*@'
      or p_url ~ '^@?[A-Za-z0-9_.-]{2,128}$'
    )
  );
$function$;
