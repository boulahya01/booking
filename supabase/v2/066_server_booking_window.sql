-- Effective booking times are absolute instants. Only the facility's hours use local time.
begin;
set local lock_timeout = '3s';

create function private.booking_grid(p public.pitches, first_day date, last_day date)
returns table(service_day date, slot_start timestamptz, slot_end timestamptz)
language sql stable set search_path = pg_catalog as $$
  select d, s, s + step
  from generate_series(0, last_day - first_day) n
  cross join lateral (select first_day + n as d, make_interval(mins => p.slot_duration_minutes) as step) day_grid
  cross join lateral generate_series(
    (d + p.open_time) at time zone p.timezone,
    ((d + p.close_time + case when p.close_time < p.open_time then interval '1 day' else interval '0' end)
      at time zone p.timezone) - step,
    step
  ) s;
$$;

create function private.booking_horizon()
returns interval language sql immutable set search_path = pg_catalog as $$ select interval '22 hours' $$;

create function private.booking_policy(p public.pitches, candidate timestamptz, checked_at timestamptz)
returns text language sql stable set search_path = pg_catalog set timezone = 'UTC' as $$
  select case
    when candidate <= checked_at then 'slot_in_past'
    when candidate > checked_at + private.booking_horizon() then 'outside_booking_window'
    when exists (select from public.bookings b where b.user_id = auth.uid()
      and b.status = 'scheduled' and b.ends_at > checked_at) then 'active_booking_exists'
    when p.booking_frequency_enabled and exists (select from public.bookings b where b.user_id = auth.uid()
      and b.pitch_id = p.id and b.status = 'scheduled'
      and b.starts_at >= candidate - make_interval(days => p.booking_frequency_days)
      and b.starts_at < candidate + make_interval(days => p.booking_frequency_days)) then 'booking_frequency_limited'
  end;
$$;

revoke all on function private.booking_grid(public.pitches,date,date), private.booking_horizon(),
  private.booking_policy(public.pitches,timestamptz,timestamptz) from public, anon, authenticated;

create or replace function public.get_pitch_availability(p_pitch_id uuid)
returns table (
  booking_id uuid,
  starts_at timestamptz,
  ends_at timestamptz,
  timezone text,
  is_available boolean,
  booked_by_me boolean,
  booker_name text,
  booker_username text,
  match_id uuid,
  match_open boolean,
  capacity integer,
  reserved_spots integer,
  joined_count integer,
  spots_left integer
)
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_pitch public.pitches%rowtype;
  v_now timestamptz := statement_timestamp();
  v_today date;
begin
  if auth.uid() is null then raise exception 'authentication_required'; end if;
  if not private.has_browse_access() then raise exception 'account_not_approved'; end if;

  select * into v_pitch from public.pitches p where p.id = p_pitch_id and p.is_active = true;
  if not found then raise exception 'pitch_not_found'; end if;

  v_today := (v_now at time zone v_pitch.timezone)::date;
  return query
  with generated as (
    select slot_start as generated_start, slot_end as generated_end
    from private.booking_grid(v_pitch, v_today - 1, ((v_now + private.booking_horizon()) at time zone v_pitch.timezone)::date)
    where slot_start > v_now and slot_start <= v_now + private.booking_horizon()
  )
  select
    b.id,
    g.generated_start,
    g.generated_end,
    v_pitch.timezone,
    b.id is null,
    coalesce(b.user_id = auth.uid(), false),
    booker.full_name,
    booker.username,
    m.id,
    coalesce(m.status = 'active' and m.visibility = 'open', false),
    v_pitch.capacity,
    coalesce(m.reserved_spots, 0) + coalesce(reservation_stats.named_reserved, 0),
    coalesce(participant_stats.joined_count, 0),
    case when m.status = 'active' and m.visibility = 'open' then greatest(
      v_pitch.capacity - 1 - coalesce(m.reserved_spots, 0) - coalesce(reservation_stats.named_reserved, 0) - coalesce(participant_stats.joined_count, 0), 0
    ) else 0 end
  from generated g
  left join public.bookings b on b.pitch_id = p_pitch_id and b.status = 'scheduled'
    and tstzrange(b.starts_at, b.ends_at, '[)') && tstzrange(g.generated_start, g.generated_end, '[)')
  left join public.profiles booker on booker.id = b.user_id
  left join public.matches m on m.booking_id = b.id and m.status = 'active'
  left join lateral (
    select count(*)::integer as joined_count from public.match_participants mp where mp.match_id = m.id
  ) participant_stats on true
  left join lateral (
    select count(*)::integer as named_reserved from public.match_reservations mr where mr.match_id = m.id
  ) reservation_stats on true
  order by g.generated_start;
end;
$$;

create or replace function public.get_pitch_availability(
  p_pitch_id uuid,
  p_local_date date
)
returns table (
  starts_at timestamptz,
  ends_at timestamptz,
  is_available boolean,
  booker_name text
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_pitch public.pitches%rowtype;
begin
  -- Retain the dated legacy RPC's ownership-only name visibility and service-day semantics.
  select * into v_pitch from public.pitches p where p.id = p_pitch_id;
  return query
  select a.starts_at, a.ends_at, a.is_available, case when a.booked_by_me then a.booker_name end
  from public.get_pitch_availability(p_pitch_id) a
  join private.booking_grid(v_pitch, p_local_date, p_local_date) g on g.slot_start = a.starts_at;
end;
$$;

-- A single statement snapshot supplies the slots, personal policy and next invalidation.
create function public.booking_availability(p_pitch_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public, pg_temp set timezone = 'UTC' as $$
declare
  p public.pitches%rowtype;
  checked_at timestamptz := statement_timestamp();
  horizon_at timestamptz := checked_at + private.booking_horizon();
  horizon_day date;
  refresh_at timestamptz;
  result jsonb;
  has_access boolean;
begin
  if auth.uid() is null then raise exception 'authentication_required'; end if;
  if not private.has_browse_access() then raise exception 'account_not_approved'; end if;
  select * into p from public.pitches where id = p_pitch_id and is_active;
  if not found then raise exception 'pitch_not_found'; end if;

  has_access := private.has_app_access();
  select coalesce(jsonb_agg(to_jsonb(a) || jsonb_build_object(
    'local_starts_at', to_char(a.starts_at at time zone p.timezone, 'YYYY-MM-DD"T"HH24:MI:SS'),
    'local_ends_at', to_char(a.ends_at at time zone p.timezone, 'YYYY-MM-DD"T"HH24:MI:SS'),
    'can_book', a.is_available and block.reason is null,
    'block_reason', block.reason
  ) order by a.starts_at), '[]'::jsonb), min(a.starts_at)
  into result, refresh_at
  from public.get_pitch_availability(p.id) a
  cross join lateral (select case when not has_access then 'account_not_approved'
    else private.booking_policy(p, a.starts_at, checked_at) end as reason) block;

  horizon_day := (horizon_at at time zone p.timezone)::date;
  select least(refresh_at, min(slot_start) - private.booking_horizon()) into refresh_at
  from private.booking_grid(p, horizon_day - 1, horizon_day + 2) where slot_start > horizon_at;
  select least(refresh_at, min(b.ends_at)) into refresh_at from public.bookings b
    where b.user_id = auth.uid() and b.status = 'scheduled' and b.ends_at > checked_at;

  return jsonb_build_object('slots', result, 'server_now', checked_at,
    'refresh_at', least(refresh_at, checked_at + interval '2 minutes'));
end;
$$;
revoke all on function public.booking_availability(uuid) from public, anon;
grant execute on function public.booking_availability(uuid) to authenticated;

create or replace function public.create_booking(p_pitch_id uuid, p_starts_at timestamptz)
returns public.bookings language plpgsql security definer set search_path = public, pg_temp as $$
declare
  actor uuid := auth.uid();
  p public.pitches%rowtype;
  local_day date;
  slot_end_at timestamptz;
  reason text;
  booked public.bookings;
  checked_at timestamptz;
begin
  if actor is null then raise exception 'authentication_required'; end if;
  if p_starts_at is null or not isfinite(p_starts_at) then raise exception 'invalid_slot'; end if;
  -- Requests arriving early cannot queue ahead of the opening.
  if p_starts_at > statement_timestamp() + private.booking_horizon() then raise exception 'outside_booking_window'; end if;
  perform pg_advisory_xact_lock(hashtextextended(actor::text, 0));
  if not private.has_app_access() then raise exception 'account_not_approved'; end if;
  select * into p from public.pitches where id = p_pitch_id and is_active for share;
  if not found then raise exception 'pitch_not_found'; end if;
  checked_at := clock_timestamp();
  reason := private.booking_policy(p, p_starts_at, checked_at);
  if reason is not null then raise exception '%', reason; end if;

  local_day := (p_starts_at at time zone p.timezone)::date;
  select g.slot_end into slot_end_at from private.booking_grid(p, local_day - 1, local_day) g
    where g.slot_start = p_starts_at;
  if not found then raise exception 'invalid_slot'; end if;
  begin
    insert into public.bookings(user_id, pitch_id, starts_at, ends_at, status, created_at)
    values (actor, p.id, p_starts_at, slot_end_at, 'scheduled', checked_at) returning * into booked;
  exception when exclusion_violation then raise exception 'slot_unavailable';
  end;
  -- An exclusion constraint may have waited for a concurrent writer.
  if p_starts_at <= clock_timestamp() then raise exception 'slot_in_past'; end if;
  return booked;
end;
$$;
-- Older installed clients retain the original table-shaped RPCs.
create function public.get_current_booking_details(p_booking_id uuid)
returns setof jsonb language sql stable security invoker set search_path = public, pg_temp as $$
  select to_jsonb(d) || jsonb_build_object('has_started', d.starts_at <= statement_timestamp())
  from public.get_booking_details(p_booking_id) d
$$;
create function public.list_my_match_activity()
returns setof jsonb language sql stable security invoker set search_path = public, pg_temp as $$
  select to_jsonb(m) || jsonb_build_object('lifecycle_status', case
    when m.ends_at <= statement_timestamp() then 'completed'
    when m.starts_at <= statement_timestamp() then 'in_progress' else 'upcoming' end)
  from public.list_my_matches() m order by m.starts_at desc
$$;
revoke all on function public.get_current_booking_details(uuid), public.list_my_match_activity() from public, anon;
grant execute on function public.get_current_booking_details(uuid), public.list_my_match_activity() to authenticated;
notify pgrst, 'reload schema';
commit;
