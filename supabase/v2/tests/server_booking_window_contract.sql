-- Run in isolated PostgreSQL after layer 066. All records roll back.
begin;
set local timezone = 'UTC';

insert into auth.users (id,email,email_confirmed_at,raw_app_meta_data,raw_user_meta_data)
values ('66000000-0000-4000-8000-000000000001','window.student@example.com',now(),
  '{"provider":"email"}','{"full_name":"Test Student","username":"window_student","student_id":"S660001"}');
update public.profiles set status='approved', identity_status='verified', verified_student_id_at=now()
where id='66000000-0000-4000-8000-000000000001';
select set_config('request.jwt.claim.sub','66000000-0000-4000-8000-000000000001',true);
insert into public.pitches(id,name,location,timezone,open_time,close_time,slot_duration_minutes)
values ('66000000-0000-4000-8000-000000000002','Window court','Test facility','UTC','08:00','10:00',30);

do $$
declare
  pit uuid := '66000000-0000-4000-8000-000000000002';
  boundary timestamptz := statement_timestamp() + interval '22 hours';
  response jsonb;
  alternate jsonb;
  reservation public.bookings;
begin
  -- Align a valid facility slot to this statement's exact opening instant.
  update public.pitches set open_time = boundary::time, close_time = (boundary + interval '2 hours')::time where id=pit;
  set local role authenticated;
  response := public.booking_availability(pit);
  if not exists (select from jsonb_array_elements(response->'slots') s
      where (s->>'starts_at')::timestamptz=boundary and (s->>'can_book')::boolean)
    or exists (select from jsonb_array_elements(response->'slots') s
      where (s->>'starts_at')::timestamptz > boundary or (s->>'starts_at')::timestamptz <= statement_timestamp())
    then raise exception 'window edge missing or out-of-window slot returned'; end if;
  set local timezone = 'Pacific/Kiritimati';
  alternate := public.booking_availability(pit);
  if alternate is distinct from response then raise exception 'session timezone changed snapshot'; end if;
  begin
    perform public.create_booking(pit, boundary + interval '1 microsecond');
    raise exception 'early booking accepted';
  exception when raise_exception then
    if sqlerrm <> 'outside_booking_window' then raise; end if;
  end;
  begin
    perform public.create_booking(pit, statement_timestamp());
    raise exception 'started slot accepted';
  exception when raise_exception then
    if sqlerrm <> 'slot_in_past' then raise; end if;
  end;
  reservation := public.create_booking(pit, boundary);
  if reservation.starts_at is distinct from boundary then raise exception 'opening boundary write failed'; end if;
  if has_table_privilege('authenticated','public.bookings','INSERT') or
     has_function_privilege('anon','public.create_booking(uuid,timestamptz)','EXECUTE')
    then raise exception 'unexpected booking privilege'; end if;
end;
$$;
rollback;
