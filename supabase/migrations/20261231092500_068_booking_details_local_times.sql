begin;
set local lock_timeout = '3s';
create or replace function public.get_current_booking_details(p_booking_id uuid)
returns setof jsonb language sql stable security invoker set search_path = public, pg_temp as $$
  select to_jsonb(d) || jsonb_build_object(
    'has_started', d.starts_at <= statement_timestamp(),
    'local_starts_at', to_char(d.starts_at at time zone d.timezone, 'YYYY-MM-DD"T"HH24:MI:SS'),
    'local_ends_at', to_char(d.ends_at at time zone d.timezone, 'YYYY-MM-DD"T"HH24:MI:SS')
  )
  from public.get_booking_details(p_booking_id) d;
$$;
commit;
