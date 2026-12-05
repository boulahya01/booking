begin;
set local lock_timeout = '3s';

-- Publishing and republishing use the same capacity accounting as joining.
create function private.check_published_capacity()
returns trigger language plpgsql security definer set search_path = pg_catalog as $$
declare
  capacity_limit integer;
  occupied integer;
begin
  select p.capacity into strict capacity_limit
  from public.bookings b join public.pitches p on p.id = b.pitch_id
  where b.id = new.booking_id for share of p;
  select 1 + new.reserved_spots
    + (select count(*) from public.match_reservations where match_id = new.id)
    + (select count(*) from public.match_participants where match_id = new.id)
  into occupied;
  if occupied > capacity_limit then raise exception 'reserved_spots_exceed_capacity'; end if;
  return new;
end;
$$;
revoke all on function private.check_published_capacity() from public, anon, authenticated;
create trigger matches_check_published_capacity before insert or update of reserved_spots, visibility on public.matches
for each row when (new.status = 'active' and new.visibility = 'open') execute function private.check_published_capacity();
commit;
