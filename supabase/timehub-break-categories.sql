-- Add typed Tea, Washroom, and Lunch/Dinner breaks while preserving legacy totals.
alter table public.timehub_attendance
  add column if not exists break_type text,
  add column if not exists tea_break_seconds integer not null default 0,
  add column if not exists washroom_break_seconds integer not null default 0,
  add column if not exists meal_break_seconds integer not null default 0;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'timehub_attendance_break_type_check') then
    alter table public.timehub_attendance
      add constraint timehub_attendance_break_type_check
      check (break_type is null or break_type in ('tea','washroom','meal'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'timehub_attendance_tea_break_seconds_check') then
    alter table public.timehub_attendance
      add constraint timehub_attendance_tea_break_seconds_check check (tea_break_seconds >= 0);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'timehub_attendance_washroom_break_seconds_check') then
    alter table public.timehub_attendance
      add constraint timehub_attendance_washroom_break_seconds_check check (washroom_break_seconds >= 0);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'timehub_attendance_meal_break_seconds_check') then
    alter table public.timehub_attendance
      add constraint timehub_attendance_meal_break_seconds_check check (meal_break_seconds >= 0);
  end if;
end;
$$;

-- Categorize the current break at the moment it ends or the employee checks out.
create or replace function public.timehub_capture_break_category()
returns trigger language plpgsql set search_path = '' as $$
declare
  elapsed integer;
begin
  if old.break_started_at is not null and new.break_started_at is null then
    elapsed := greatest(0, floor(extract(epoch from (coalesce(new.check_out_at, now()) - old.break_started_at)))::integer);
    if old.break_type = 'tea' then
      new.tea_break_seconds := old.tea_break_seconds + elapsed;
    elsif old.break_type = 'washroom' then
      new.washroom_break_seconds := old.washroom_break_seconds + elapsed;
    elsif old.break_type = 'meal' then
      new.meal_break_seconds := old.meal_break_seconds + elapsed;
    end if;
    new.break_type := null;
  end if;
  return new;
end;
$$;

drop trigger if exists timehub_capture_break_category on public.timehub_attendance;
create trigger timehub_capture_break_category
  before update of break_started_at on public.timehub_attendance
  for each row execute function public.timehub_capture_break_category();

drop function if exists public.timehub_start_break();
create or replace function public.timehub_start_break(break_kind text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_timehub_permission(auth.uid(),'own') then
    raise exception 'TimeHub access has not been granted';
  end if;
  if break_kind is null or break_kind not in ('tea','washroom','meal') then
    raise exception 'Choose Tea, Washroom, or Lunch/Dinner break';
  end if;
  update public.timehub_attendance
  set break_started_at=now(), break_type=break_kind, updated_at=now()
  where user_id=auth.uid()
    and attendance_date=public.timehub_local_date()
    and check_out_at is null
    and break_started_at is null;
  if not found then raise exception 'Check in first; a break may already be active'; end if;
end;
$$;

revoke all on function public.timehub_start_break(text) from public;
grant execute on function public.timehub_start_break(text) to authenticated;

comment on column public.timehub_attendance.break_type is 'Current active break category: tea, washroom, or meal.';
comment on column public.timehub_attendance.tea_break_seconds is 'Accumulated Tea break seconds.';
comment on column public.timehub_attendance.washroom_break_seconds is 'Accumulated Washroom break seconds.';
comment on column public.timehub_attendance.meal_break_seconds is 'Accumulated Lunch/Dinner break seconds.';
