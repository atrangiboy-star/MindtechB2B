-- Give Administrators the same authenticated workspace-segment permissions as Super Admins.
-- Apply after reports-access-department-scope-migration.sql and department-archive-migration.sql.

begin;

-- Reports, saved dashboards, and each Administrator's own in-progress builder draft.
drop policy if exists "role scoped saved views" on public.saved_views;
create policy "role scoped saved views" on public.saved_views
  for all to authenticated
  using (
    (view_type='dashboard' and (auth.jwt()->>'aal')='aal2' and public.is_workspace_admin())
    or (view_type<>'dashboard' and (auth.jwt()->>'aal')='aal2' and exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active) and (owner_id=auth.uid() or public.is_workspace_admin()))
  )
  with check (
    (view_type='dashboard' and (auth.jwt()->>'aal')='aal2' and public.is_workspace_admin())
    or (view_type<>'dashboard' and (auth.jwt()->>'aal')='aal2' and exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active) and (owner_id=auth.uid() or public.is_workspace_admin()))
  );

drop policy if exists "super admin manages report builder drafts" on public.report_builder_drafts;
drop policy if exists "workspace admins manage report builder drafts" on public.report_builder_drafts;
create policy "workspace admins manage report builder drafts" on public.report_builder_drafts
  for all to authenticated
  using (owner_id=auth.uid() and (auth.jwt()->>'aal')='aal2' and public.is_workspace_admin())
  with check (owner_id=auth.uid() and (auth.jwt()->>'aal')='aal2' and public.is_workspace_admin());

-- Admins can manage the same member and department access settings in the workspace.
drop policy if exists "super admins manage profiles" on public.profiles;
drop policy if exists "admins manage profiles" on public.profiles;
create policy "workspace admins manage profiles" on public.profiles
  for all to authenticated
  using (public.is_workspace_admin()) with check (public.is_workspace_admin());

drop policy if exists "super admins manage department access" on public.department_access;
drop policy if exists "workspace admins manage department access" on public.department_access;
create policy "workspace admins manage department access" on public.department_access
  for all to authenticated
  using (public.is_workspace_admin()) with check (public.is_workspace_admin());

drop policy if exists "super admins update departments" on public.departments;
drop policy if exists "workspace admins update departments" on public.departments;
create policy "workspace admins update departments" on public.departments
  for update to authenticated
  using (public.is_workspace_admin()) with check (public.is_workspace_admin());

-- Allow either workspace administrator to delete department tables, archive/restore
-- departments, and permanently purge departments after archiving.
create or replace function public.delete_department_board(target_board_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare deleted_name text;
begin
  select b.name into deleted_name
  from public.boards b
  where b.id = target_board_id and b.department_id is not null
    and public.is_workspace_admin()
  for update;
  if deleted_name is null then
    raise exception 'Department table was not found or you do not have permission to delete it';
  end if;
  delete from public.task_activity
    where task_id in (select t.id from public.workspace_tasks t where t.board_id = target_board_id);
  delete from public.workspace_tasks where board_id = target_board_id;
  delete from public.boards where id = target_board_id;
  return deleted_name;
end;
$$;
revoke all on function public.delete_department_board(uuid) from public;
grant execute on function public.delete_department_board(uuid) to authenticated;

create or replace function public.archive_department(target_department_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare archived_name text;
begin
  if not public.is_workspace_admin() then
    raise exception 'Only workspace administrators can archive a department';
  end if;
  update public.departments set is_active = false
  where id = target_department_id and is_active
  returning name into archived_name;
  if archived_name is null then
    raise exception 'Department was not found or is already archived';
  end if;
  return archived_name;
end;
$$;

create or replace function public.restore_department(target_department_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare restored_name text;
begin
  if not public.is_workspace_admin() then
    raise exception 'Only workspace administrators can restore a department';
  end if;
  update public.departments set is_active = true
  where id = target_department_id and not is_active
  returning name into restored_name;
  if restored_name is null then
    raise exception 'Department was not found or is already active';
  end if;
  return restored_name;
end;
$$;

create or replace function public.purge_archived_department(target_department_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare department_name text; department_active boolean;
begin
  if not public.is_workspace_admin() then
    raise exception 'Only workspace administrators can permanently delete archived departments';
  end if;

  select d.name, d.is_active into department_name, department_active
  from public.departments d where d.id = target_department_id for update;
  if department_name is null then raise exception 'Department was not found'; end if;
  if department_active then raise exception 'Archive the department before permanently deleting it'; end if;

  delete from public.task_activity a
  where a.task_id in (
    select t.id from public.workspace_tasks t
    where t.board_id in (select b.id from public.boards b where b.department_id = target_department_id)
      or (t.board_id is null and t.department = department_name)
  );
  delete from public.workspace_tasks t
  where t.board_id in (select b.id from public.boards b where b.department_id = target_department_id)
    or (t.board_id is null and t.department = department_name);
  delete from public.boards b where b.department_id = target_department_id;
  delete from public.department_access da where da.department_id = target_department_id;
  update public.profiles p set department = null where p.department = department_name;
  delete from public.departments d where d.id = target_department_id;
  return department_name;
end;
$$;

revoke all on function public.archive_department(uuid) from public;
revoke all on function public.restore_department(uuid) from public;
revoke all on function public.purge_archived_department(uuid) from public, anon;
grant execute on function public.archive_department(uuid) to authenticated;
grant execute on function public.restore_department(uuid) to authenticated;
grant execute on function public.purge_archived_department(uuid) to authenticated;

commit;

