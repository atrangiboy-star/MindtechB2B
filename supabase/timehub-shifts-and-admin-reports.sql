-- Per-employee shift configuration and historical attendance schedule snapshots.
alter table public.timehub_access
  add column if not exists shift_start_time time not null default '09:00',
  add column if not exists shift_end_time time not null default '18:00',
  add column if not exists shift_grace_minutes integer not null default 0 check (shift_grace_minutes between 0 and 240),
  add column if not exists shift_work_days smallint[] not null default array[1,2,3,4,5]::smallint[],
  add column if not exists time_zone text not null default 'Asia/Kolkata';

alter table public.timehub_attendance
  add column if not exists scheduled_check_in_at timestamptz,
  add column if not exists scheduled_check_out_at timestamptz,
  add column if not exists shift_grace_minutes integer not null default 0,
  add column if not exists time_zone text not null default 'Asia/Kolkata';

create or replace function public.timehub_check_in()
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  new_id uuid;
  zone text;
  local_day date;
  shift_start time;
  shift_end time;
  grace integer;
  work_days smallint[];
  scheduled_start timestamptz;
  scheduled_end timestamptz;
begin
  if not public.has_timehub_permission(auth.uid(),'own') then raise exception 'TimeHub access has not been granted'; end if;
  select a.time_zone,a.shift_start_time,a.shift_end_time,a.shift_grace_minutes,a.shift_work_days
    into zone,shift_start,shift_end,grace,work_days from public.timehub_access a where a.user_id=auth.uid();
  zone:=coalesce(zone,'Asia/Kolkata');
  local_day:=(now() at time zone zone)::date;
  if not ((extract(isodow from local_day)::smallint)=any(work_days)) then
    raise exception 'Your configured shift does not include today';
  end if;
  scheduled_start:=((local_day::text||' '||shift_start::text)::timestamp at time zone zone);
  scheduled_end:=(((local_day+case when shift_end<=shift_start then 1 else 0 end)::text||' '||shift_end::text)::timestamp at time zone zone);
  insert into public.timehub_attendance(user_id,attendance_date,scheduled_check_in_at,scheduled_check_out_at,shift_grace_minutes,time_zone)
  values(auth.uid(),local_day,scheduled_start,scheduled_end,grace,zone) returning id into new_id;
  return new_id;
exception when unique_violation then raise exception 'You have already checked in today';
end;
$$;

drop policy if exists "admins delete TimeHub attendance" on public.timehub_attendance;
create policy "admins delete TimeHub attendance" on public.timehub_attendance for delete to authenticated
  using (public.is_workspace_admin());
grant delete on public.timehub_attendance to authenticated;

comment on column public.timehub_attendance.scheduled_check_in_at is 'Shift start snapshot captured at check-in; used for historical lateness reports.';
comment on column public.timehub_attendance.scheduled_check_out_at is 'Shift end snapshot captured at check-in.';

create or replace function public.can_view_timehub_employee(employee uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2' and (
      public.is_workspace_admin()
      or public.has_timehub_permission(auth.uid(),'reports')
      or (exists(select 1 from public.profiles p where p.id=employee and p.is_active) and (
        (employee=auth.uid() and public.has_timehub_permission(auth.uid(),'own'))
        or (public.has_timehub_permission(auth.uid(),'team') and exists(
          select 1 from public.timehub_team_access ta where ta.manager_user_id=auth.uid() and ta.employee_user_id=employee
        ))
      ))
    );
$$;
