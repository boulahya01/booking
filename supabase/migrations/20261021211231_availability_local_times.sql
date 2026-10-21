-- Keep UTC booking instants intact and calculate display times with server tzdata.
-- Older mobile browsers can have outdated Africa/Casablanca timezone rules.
begin;

create or replace function public.get_pitch_availability_local(p_pitch_id uuid)
returns setof jsonb
language sql
stable
security invoker
set search_path = public, pg_temp
as $$
  select to_jsonb(slot) || jsonb_build_object(
    'local_starts_at', to_char(slot.starts_at at time zone slot.timezone, 'YYYY-MM-DD"T"HH24:MI:SS'),
    'local_ends_at', to_char(slot.ends_at at time zone slot.timezone, 'YYYY-MM-DD"T"HH24:MI:SS')
  )
  from public.get_pitch_availability(p_pitch_id) slot
  order by slot.starts_at;
$$;

revoke all on function public.get_pitch_availability_local(uuid) from public, anon;
grant execute on function public.get_pitch_availability_local(uuid) to authenticated;

commit;
