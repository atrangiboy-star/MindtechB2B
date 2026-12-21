-- Department Managers can manage TimeHub grants and teams inside their active department.
-- Administrators and Super Admins retain workspace-wide access and report-grant control.

create or replace function public.can_manage_timehub_access(target_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2' and exists (
    select 1 from public.profiles actor
    where actor.id=auth.uid() and actor.is_active
      and (
        lower(regexp_replace(coalesce(actor.role,''),'[[:space:]_-]+','','g')) in ('superadmin','administrator','admin')
        or lower(actor.email)='amaan.d@mindtechb2b.com'
        or (
          lower(regexp_replace(coalesce(actor.role,''),'[[:space:]_-]+','','g'))='departmentmanager'
          and exists (
            select 1 from public.profiles employee
            where employee.id=target_user and employee.is_active
              and nullif(trim(actor.department),'') is not null
              and employee.department=actor.department
          )
        )
      )
  );
$$;

create or replace function public.can_manage_timehub_team_access(manager_user uuid, employee_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2' and exists (
    select 1 from public.profiles actor
    where actor.id=auth.uid() and actor.is_active
      and (
        lower(regexp_replace(coalesce(actor.role,''),'[[:space:]_-]+','','g')) in ('superadmin','administrator','admin')
        or lower(actor.email)='amaan.d@mindtechb2b.com'
        or (
          lower(regexp_replace(coalesce(actor.role,''),'[[:space:]_-]+','','g'))='departmentmanager'
          and manager_user=auth.uid()
          and exists (
            select 1 from public.profiles employee
            where employee.id=employee_user and employee.is_active
              and nullif(trim(actor.department),'') is not null
              and employee.department=actor.department
          )
        )
      )
  );
$$;

create or replace function public.can_grant_timehub_reports()
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2' and exists (
    select 1 from public.profiles actor
    where actor.id=auth.uid() and actor.is_active
      and (
        lower(regexp_replace(coalesce(actor.role,''),'[[:space:]_-]+','','g')) in ('superadmin','administrator','admin')
        or lower(actor.email)='amaan.d@mindtechb2b.com'
      )
  );
$$;

grant execute on function public.can_manage_timehub_access(uuid) to authenticated;
grant execute on function public.can_manage_timehub_team_access(uuid,uuid) to authenticated;
grant execute on function public.can_grant_timehub_reports() to authenticated;

drop policy if exists "department managers read department profiles for TimeHub" on public.profiles;
create policy "department managers read department profiles for TimeHub"
  on public.profiles for select to authenticated
  using (public.can_manage_timehub_access(id));

drop policy if exists "department managers manage department TimeHub access" on public.timehub_access;
create policy "department managers manage department TimeHub access"
  on public.timehub_access for all to authenticated
  using (public.can_manage_timehub_access(user_id))
  with check (public.can_manage_timehub_access(user_id) and (not can_view_reports or public.can_grant_timehub_reports()));

drop policy if exists "TimeHub report grants are admin controlled" on public.timehub_access;
create policy "TimeHub report grants are admin controlled"
  on public.timehub_access as restrictive for all to authenticated
  using (true)
  with check (not can_view_reports or public.can_grant_timehub_reports());
drop policy if exists "department managers manage department TimeHub teams" on public.timehub_team_access;
create policy "department managers manage department TimeHub teams"
  on public.timehub_team_access for all to authenticated
  using (public.can_manage_timehub_team_access(manager_user_id,employee_user_id))
  with check (public.can_manage_timehub_team_access(manager_user_id,employee_user_id));
