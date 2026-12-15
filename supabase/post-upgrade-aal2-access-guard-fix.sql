-- Restore MFA and active-account checks on access helpers overwritten by the
-- major upgrade. Apply after major-upgrade-migration.sql.
begin;

create or replace function public.can_access_board(board_key uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2'
    and exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active)
    and (public.is_workspace_admin()
      or exists (
        select 1 from public.boards b join public.departments d on d.id=b.department_id
        where b.id=board_key and d.is_active and public.can_access_department(d.name)
      )
      or public.has_explicit_board_access(board_key)
      or exists(select 1 from public.workspace_tasks t where t.board_id=board_key and public.has_task_permission(t.id,'view')));
$$;
grant execute on function public.can_access_board(uuid) to authenticated;

create or replace function public.can_access_task(task_key text)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2'
    and exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active)
    and (public.is_workspace_admin() or exists (
      select 1 from public.workspace_tasks t
      where t.id=task_key and (public.can_access_department(t.department)
        or public.has_explicit_board_access(t.board_id)
        or public.has_task_permission(t.id,'view'))
    ));
$$;
grant execute on function public.can_access_task(text) to authenticated;

create or replace function public.can_add_task(board_key uuid, department_name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2'
    and exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active)
    and (public.is_workspace_admin()
      or public.can_access_department(department_name)
      or exists(
        select 1 from public.board_access a
        where a.board_id=board_key and lower(a.email)=lower(auth.jwt()->>'email')
          and a.can_view and a.can_add
      ));
$$;
grant execute on function public.can_add_task(uuid,text) to authenticated;

commit;

