-- MindTech Workflow major upgrade.
-- Apply after administrator-workspace-parity-migration.sql and aal2-enforcement-migration.sql.
-- Additive data changes only. Existing workspace rows are preserved.

begin;

-- User lifecycle: inactive profiles lose database access immediately, while their
-- authored records and audit snapshots remain available to authorized users.
alter table public.profiles
  add column if not exists is_active boolean not null default true,
  add column if not exists deactivated_at timestamptz,
  add column if not exists deactivated_by uuid references auth.users(id) on delete set null;

alter table public.task_comments alter column author_id drop not null;
alter table public.task_comments drop constraint if exists task_comments_author_id_fkey;
alter table public.task_comments add constraint task_comments_author_id_fkey
  foreign key (author_id) references auth.users(id) on delete set null;
alter table public.task_comments
  add column if not exists author_name text not null default 'Workspace member',
  add column if not exists author_email text not null default '';
update public.task_comments c set
  author_name=coalesce(nullif(p.full_name,''),p.email,'Workspace member'),
  author_email=coalesce(p.email,'')
from public.profiles p where p.id=c.author_id;
create or replace function public.preserve_comment_author()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.author_id is not null then
    select coalesce(nullif(p.full_name,''),p.email,'Workspace member'),coalesce(p.email,'')
      into new.author_name,new.author_email from public.profiles p where p.id=new.author_id;
  end if;
  return new;
end;
$$;
drop trigger if exists preserve_comment_author on public.task_comments;
create trigger preserve_comment_author before insert or update of author_id on public.task_comments
  for each row execute function public.preserve_comment_author();

alter table public.task_activity
  add column if not exists actor_name text not null default 'Workspace member',
  add column if not exists actor_email text not null default '';
update public.task_activity a set
  actor_name=coalesce(nullif(p.full_name,''),p.email,'Workspace member'),
  actor_email=coalesce(p.email,'')
from public.profiles p where p.id=a.actor_id;
create or replace function public.record_task_activity()
returns trigger language plpgsql security definer set search_path = '' as $$
declare actor_label text; actor_mail text;
begin
  select coalesce(nullif(p.full_name,''),p.email,'Workspace member'),coalesce(p.email,'')
    into actor_label,actor_mail from public.profiles p where p.id=auth.uid();
  actor_label:=coalesce(actor_label,'Workspace member'); actor_mail:=coalesce(actor_mail,'');
  if tg_op='INSERT' then
    insert into public.task_activity(task_id,actor_id,actor_name,actor_email,action,after_value)
      values(new.id,auth.uid(),actor_label,actor_mail,'created',to_jsonb(new));
    return new;
  elsif tg_op='UPDATE' then
    insert into public.task_activity(task_id,actor_id,actor_name,actor_email,action,before_value,after_value)
      values(new.id,auth.uid(),actor_label,actor_mail,'updated',to_jsonb(old),to_jsonb(new));
    new.last_manual_update=now();
    return new;
  else
    insert into public.task_activity(task_id,actor_id,actor_name,actor_email,action,before_value)
      values(old.id,auth.uid(),actor_label,actor_mail,'deleted',to_jsonb(old));
    return old;
  end if;
end;
$$;

create or replace function public.is_workspace_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2' and exists (
    select 1 from public.profiles p
    where p.id=auth.uid() and p.is_active
      and (p.role in ('Super Admin','Administrator') or lower(p.email)='amaan.d@mindtechb2b.com')
  );
$$;
create or replace function public.is_super_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2' and exists (
    select 1 from public.profiles p
    where p.id=auth.uid() and p.is_active
      and (p.role='Super Admin' or lower(p.email)='amaan.d@mindtechb2b.com')
  );
$$;
create or replace function public.is_company_workspace_user()
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2'
    and split_part(lower(coalesce(auth.jwt()->>'email','')),'@',2)='mindtechb2b.com'
    and exists (select 1 from public.profiles p where p.id=auth.uid() and p.is_active);
$$;

create or replace function public.can_access_department(dept_name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2'
    and exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active)
    and (public.is_workspace_admin() or exists (
      select 1 from public.departments d
      where d.name=dept_name and d.is_active and (
        exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active and p.department=dept_name)
        or exists(select 1 from public.department_access da where da.department_id=d.id and lower(da.email)=lower(auth.jwt()->>'email'))
      )
    ));
$$;
grant execute on function public.can_access_department(text) to authenticated;

drop policy if exists "active member reads own profile" on public.profiles;
create policy "active member reads own profile" on public.profiles
  for select to authenticated using (id=auth.uid() or public.is_workspace_admin());

-- Per-user table grants. Department grants retain their current access behavior;
-- these flags govern people granted access to an individual board.
alter table public.board_access
  add column if not exists can_view boolean not null default true,
  add column if not exists can_edit boolean not null default true,
  add column if not exists can_add boolean not null default true,
  add column if not exists can_delete boolean not null default true;

create table if not exists public.task_access (
  task_id text not null references public.workspace_tasks(id) on delete cascade,
  email text not null check (split_part(lower(email),'@',2)='mindtechb2b.com'),
  can_view boolean not null default true,
  can_edit boolean not null default false,
  can_delete boolean not null default false,
  granted_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key(task_id,email)
);
alter table public.task_access enable row level security;
grant select,insert,update,delete on public.task_access to authenticated;

create or replace function public.has_task_permission(task_key text, permission_name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2'
    and exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active)
    and exists (
    select 1 from public.task_access a
    where a.task_id=task_key and lower(a.email)=lower(auth.jwt()->>'email')
      and case permission_name when 'edit' then a.can_edit when 'delete' then a.can_delete else a.can_view end
  );
$$;

create or replace function public.has_explicit_board_access(board_key uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2'
    and exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active)
    and exists (
    select 1 from public.board_access a
    where a.board_id=board_key and lower(a.email)=lower(auth.jwt()->>'email') and a.can_view
  );
$$;
create or replace function public.can_access_board(board_key uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_workspace_admin()
    or exists (
      select 1 from public.boards b join public.departments d on d.id=b.department_id
      where b.id=board_key and d.is_active and public.can_access_department(d.name)
    )
    or public.has_explicit_board_access(board_key)
    or exists(select 1 from public.workspace_tasks t where t.board_id=board_key and public.has_task_permission(t.id,'view'));
$$;
create or replace function public.can_manage_board_columns(board_key uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_workspace_admin()
    or exists (
      select 1 from public.boards b join public.departments d on d.id=b.department_id
      where b.id=board_key and d.is_active and public.can_access_department(d.name)
    )
    or exists (
      select 1 from public.board_access a
      where a.board_id=board_key and lower(a.email)=lower(auth.jwt()->>'email') and a.can_edit
    );
$$;
create or replace function public.can_add_board_column(board_key uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_workspace_admin() or exists(
    select 1 from public.boards b join public.departments d on d.id=b.department_id
    where b.id=board_key and d.is_active and public.can_access_department(d.name)
  ) or exists(select 1 from public.board_access a where a.board_id=board_key
    and lower(a.email)=lower(auth.jwt()->>'email') and a.can_add and a.can_view);
$$;
create or replace function public.can_edit_board_column(board_key uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_workspace_admin() or exists(
    select 1 from public.boards b join public.departments d on d.id=b.department_id
    where b.id=board_key and d.is_active and public.can_access_department(d.name)
  ) or exists(select 1 from public.board_access a where a.board_id=board_key
    and lower(a.email)=lower(auth.jwt()->>'email') and a.can_edit and a.can_view);
$$;
create or replace function public.can_delete_board_column(board_key uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_workspace_admin() or exists(
    select 1 from public.boards b join public.departments d on d.id=b.department_id
    where b.id=board_key and d.is_active and public.can_access_department(d.name)
  ) or exists(select 1 from public.board_access a where a.board_id=board_key
    and lower(a.email)=lower(auth.jwt()->>'email') and a.can_delete and a.can_view);
$$;
create or replace function public.can_access_task(task_key text)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_workspace_admin() or exists (
    select 1 from public.workspace_tasks t
    where t.id=task_key and (public.can_access_department(t.department) or public.has_explicit_board_access(t.board_id) or public.has_task_permission(t.id,'view'))
  );
$$;
create or replace function public.can_edit_task(task_key text)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_workspace_admin() or exists (
    select 1 from public.workspace_tasks t
    where t.id=task_key and (
      public.can_access_department(t.department)
      or exists(select 1 from public.board_access a where a.board_id=t.board_id and lower(a.email)=lower(auth.jwt()->>'email') and a.can_view and a.can_edit)
      or public.has_task_permission(t.id,'edit')
    )
  );
$$;
create or replace function public.can_delete_task(task_key text)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_workspace_admin() or exists (
    select 1 from public.workspace_tasks t
    where t.id=task_key and (
      public.can_access_department(t.department)
      or
      exists(select 1 from public.board_access a where a.board_id=t.board_id and lower(a.email)=lower(auth.jwt()->>'email') and a.can_view and a.can_delete)
      or public.has_task_permission(t.id,'delete')
    )
  );
$$;
create or replace function public.can_add_task(board_key uuid, department_name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.is_workspace_admin()
    or public.can_access_department(department_name)
    or exists(
      select 1 from public.board_access a
      where a.board_id=board_key and lower(a.email)=lower(auth.jwt()->>'email') and a.can_view and a.can_add
    );
$$;

-- Replace policies as a set so no older permissive policy can bypass the CRUD grants.
do $$ declare p record; begin
  for p in select schemaname,tablename,policyname from pg_policies
    where schemaname='public' and tablename=any(array[
      'departments','board_access','task_access','boards','board_columns','workspace_tasks','task_assignees',
      'task_dependencies','task_links','task_comments'
    ])
  loop execute format('drop policy if exists %I on %I.%I',p.policyname,p.schemaname,p.tablename); end loop;
end $$;

create policy "members read accessible departments" on public.departments for select to authenticated
  using (is_active and public.can_access_department(name));
create policy "admins manage departments" on public.departments for all to authenticated
  using (public.is_workspace_admin()) with check (public.is_workspace_admin());

create policy "admins manage board grants" on public.board_access for all to authenticated
  using (public.is_workspace_admin()) with check (public.is_workspace_admin());
create policy "members read their board grants" on public.board_access for select to authenticated
  using (public.is_workspace_admin() or (public.is_company_workspace_user() and lower(email)=lower(auth.jwt()->>'email')));
create policy "admins manage task grants" on public.task_access for all to authenticated
  using (public.is_workspace_admin()) with check (public.is_workspace_admin());
create policy "members read their task grants" on public.task_access for select to authenticated
  using (public.is_workspace_admin() or (public.is_company_workspace_user() and lower(email)=lower(auth.jwt()->>'email')));
create policy "members read permitted boards" on public.boards for select to authenticated
  using (public.can_access_board(id));
create policy "admins create boards" on public.boards for insert to authenticated
  with check (public.is_workspace_admin());
create policy "admins update boards" on public.boards for update to authenticated
  using (public.is_workspace_admin()) with check (public.is_workspace_admin());
create policy "admins delete boards" on public.boards for delete to authenticated
  using (public.is_workspace_admin());
create policy "members read permitted columns" on public.board_columns for select to authenticated
  using (public.can_access_board(board_id));
create policy "permitted users add columns" on public.board_columns for insert to authenticated
  with check (public.can_add_board_column(board_id) and (column_type<>'formula' or public.is_workspace_admin()));
create policy "permitted users edit columns" on public.board_columns for update to authenticated
  using (public.can_edit_board_column(board_id) and (column_type<>'formula' or public.is_workspace_admin()))
  with check (public.can_edit_board_column(board_id) and (column_type<>'formula' or public.is_workspace_admin()));
create policy "permitted users delete columns" on public.board_columns for delete to authenticated
  using (public.can_delete_board_column(board_id) and (column_type<>'formula' or public.is_workspace_admin()));
create policy "members read permitted tasks" on public.workspace_tasks for select to authenticated
  using (public.can_access_task(id));
create policy "permitted users add tasks" on public.workspace_tasks for insert to authenticated
  with check (public.is_company_workspace_user() and (created_by is null or created_by=auth.uid()) and public.can_add_task(board_id,department));
create policy "permitted users edit tasks" on public.workspace_tasks for update to authenticated
  using (public.can_edit_task(id)) with check (public.can_edit_task(id));
create policy "permitted users delete tasks" on public.workspace_tasks for delete to authenticated
  using (public.can_delete_task(id));

create policy "members read permitted assignees" on public.task_assignees for select to authenticated
  using (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_access_task(t.id)));
create policy "editors add assignees" on public.task_assignees for insert to authenticated
  with check (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_edit_task(t.id)));
create policy "editors edit assignees" on public.task_assignees for update to authenticated
  using (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_edit_task(t.id)))
  with check (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_edit_task(t.id)));
create policy "authorized users delete assignees" on public.task_assignees for delete to authenticated
  using (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_delete_task(t.id)));
create policy "members read permitted dependencies" on public.task_dependencies for select to authenticated
  using (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_access_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=depends_on_task_id and public.can_access_task(t.id)));
create policy "editors add dependencies" on public.task_dependencies for insert to authenticated
  with check (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_edit_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=depends_on_task_id and public.can_edit_task(t.id)));
create policy "editors edit dependencies" on public.task_dependencies for update to authenticated
  using (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_edit_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=depends_on_task_id and public.can_edit_task(t.id)))
  with check (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_edit_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=depends_on_task_id and public.can_edit_task(t.id)));
create policy "authorized users delete dependencies" on public.task_dependencies for delete to authenticated
  using (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_delete_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=depends_on_task_id and public.can_delete_task(t.id)));
create policy "members read permitted links" on public.task_links for select to authenticated
  using (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_access_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=linked_task_id and public.can_access_task(t.id)));
create policy "editors add links" on public.task_links for insert to authenticated
  with check (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_edit_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=linked_task_id and public.can_edit_task(t.id)));
create policy "editors edit links" on public.task_links for update to authenticated
  using (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_edit_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=linked_task_id and public.can_edit_task(t.id)))
  with check (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_edit_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=linked_task_id and public.can_edit_task(t.id)));
create policy "authorized users delete links" on public.task_links for delete to authenticated
  using (exists(select 1 from public.workspace_tasks t where t.id=task_id and public.can_delete_task(t.id))
    and exists(select 1 from public.workspace_tasks t where t.id=linked_task_id and public.can_delete_task(t.id)));
create policy "members read permitted comments" on public.task_comments for select to authenticated
  using (public.can_access_task(task_id));
create policy "editors add comments" on public.task_comments for insert to authenticated
  with check (author_id=auth.uid() and public.can_edit_task(task_id));
create policy "authors or admins edit comments" on public.task_comments for update to authenticated
  using ((author_id=auth.uid() and public.can_edit_task(task_id)) or public.is_workspace_admin())
  with check ((author_id=auth.uid() and public.can_edit_task(task_id)) or public.is_workspace_admin());
create policy "authors or admins delete comments" on public.task_comments for delete to authenticated
  using (public.can_delete_task(task_id));

-- User-specific board column layouts are separate from shared table metadata.
create table if not exists public.board_column_preferences (
  user_id uuid not null references auth.users(id) on delete cascade,
  board_id uuid not null references public.boards(id) on delete cascade,
  column_ids jsonb not null default '[]'::jsonb check (jsonb_typeof(column_ids)='array'),
  updated_at timestamptz not null default now(),
  primary key(user_id,board_id)
);
alter table public.board_column_preferences enable row level security;
drop policy if exists "members manage own board column preferences" on public.board_column_preferences;
create policy "members manage own board column preferences" on public.board_column_preferences
  for all to authenticated using (user_id=auth.uid() and public.can_access_board(board_id))
  with check (user_id=auth.uid() and public.can_access_board(board_id));
grant select,insert,update,delete on public.board_column_preferences to authenticated;

-- TimeHub has independent grants, team assignments, and attendance records.
create table if not exists public.timehub_access (
  user_id uuid primary key references auth.users(id) on delete cascade,
  can_access boolean not null default true,
  can_view_team boolean not null default false,
  can_view_reports boolean not null default false,
  granted_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);
create table if not exists public.timehub_team_access (
  manager_user_id uuid not null references auth.users(id) on delete cascade,
  employee_user_id uuid not null references auth.users(id) on delete cascade,
  granted_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key(manager_user_id,employee_user_id),
  check(manager_user_id<>employee_user_id)
);
create table if not exists public.timehub_attendance (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  employee_name text not null default 'Employee',
  employee_email text not null default '',
  attendance_date date not null,
  check_in_at timestamptz not null default now(),
  check_out_at timestamptz,
  break_started_at timestamptz,
  break_seconds integer not null default 0 check (break_seconds>=0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(user_id,attendance_date)
);
alter table public.timehub_attendance
  add column if not exists employee_name text not null default 'Employee',
  add column if not exists employee_email text not null default '';
update public.timehub_attendance a set
  employee_name=coalesce(nullif(p.full_name,''),p.email,'Employee'),
  employee_email=coalesce(p.email,'')
from public.profiles p where p.id=a.user_id;
create or replace function public.preserve_timehub_employee()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  select coalesce(nullif(p.full_name,''),p.email,'Former employee'),coalesce(p.email,'')
    into new.employee_name,new.employee_email from public.profiles p where p.id=new.user_id;
  if not found then
    new.employee_name:=coalesce(nullif(new.employee_name,''),'Former employee');
    new.employee_email:=coalesce(new.employee_email,'');
  end if;
  return new;
end;
$$;
drop trigger if exists preserve_timehub_employee on public.timehub_attendance;
create trigger preserve_timehub_employee before insert on public.timehub_attendance
  for each row execute function public.preserve_timehub_employee();
create index if not exists timehub_attendance_user_day_idx on public.timehub_attendance(user_id,attendance_date desc);
alter table public.timehub_access enable row level security;
alter table public.timehub_team_access enable row level security;
alter table public.timehub_attendance enable row level security;

create or replace function public.has_timehub_permission(target_user uuid, permission_name text)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2' and exists(
    select 1 from public.profiles p join public.timehub_access a on a.user_id=p.id
    where p.id=target_user and p.is_active
      and case permission_name when 'own' then a.can_access when 'team' then a.can_view_team when 'reports' then a.can_view_reports else false end
  );
$$;
create or replace function public.can_view_timehub_employee(employee uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (auth.jwt()->>'aal')='aal2' and (
      public.has_timehub_permission(auth.uid(),'reports')
      or (exists(select 1 from public.profiles p where p.id=employee and p.is_active) and (
        (employee=auth.uid() and public.has_timehub_permission(auth.uid(),'own'))
        or (public.has_timehub_permission(auth.uid(),'team') and exists(
        select 1 from public.timehub_team_access ta where ta.manager_user_id=auth.uid() and ta.employee_user_id=employee
        ))
      ))
    );
$$;
drop policy if exists "members read own TimeHub grant" on public.timehub_access;
drop policy if exists "admins manage TimeHub grants" on public.timehub_access;
drop policy if exists "members read assigned TimeHub team" on public.timehub_team_access;
drop policy if exists "admins manage TimeHub team access" on public.timehub_team_access;
drop policy if exists "authorized users read TimeHub attendance" on public.timehub_attendance;
create policy "members read own TimeHub grant" on public.timehub_access for select to authenticated
  using ((public.is_company_workspace_user() and user_id=auth.uid()) or public.is_workspace_admin());
create policy "admins manage TimeHub grants" on public.timehub_access for all to authenticated
  using (public.is_workspace_admin()) with check (public.is_workspace_admin());
create policy "members read assigned TimeHub team" on public.timehub_team_access for select to authenticated
  using ((public.is_company_workspace_user() and manager_user_id=auth.uid() and public.has_timehub_permission(auth.uid(),'team')) or public.is_workspace_admin());
create policy "admins manage TimeHub team access" on public.timehub_team_access for all to authenticated
  using (public.is_workspace_admin()) with check (public.is_workspace_admin());
create policy "authorized users read TimeHub attendance" on public.timehub_attendance for select to authenticated
  using (public.can_view_timehub_employee(user_id));
grant select,insert,update,delete on public.timehub_access,public.timehub_team_access,public.timehub_attendance to authenticated;

create or replace function public.timehub_local_date()
returns date language sql stable set search_path = '' as $$
  select (now() at time zone 'Asia/Kolkata')::date;
$$;
create or replace function public.timehub_check_in()
returns uuid language plpgsql security definer set search_path = '' as $$
declare new_id uuid;
begin
  if not public.has_timehub_permission(auth.uid(),'own') then raise exception 'TimeHub access has not been granted'; end if;
  insert into public.timehub_attendance(user_id,attendance_date)
  values(auth.uid(),public.timehub_local_date()) returning id into new_id;
  return new_id;
exception when unique_violation then raise exception 'You have already checked in today';
end;
$$;
create or replace function public.timehub_start_break()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_timehub_permission(auth.uid(),'own') then raise exception 'TimeHub access has not been granted'; end if;
  update public.timehub_attendance set break_started_at=now(),updated_at=now()
  where user_id=auth.uid() and attendance_date=public.timehub_local_date() and check_out_at is null and break_started_at is null;
  if not found then raise exception 'Check in first; a break may already be active'; end if;
end;
$$;
create or replace function public.timehub_end_break()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_timehub_permission(auth.uid(),'own') then raise exception 'TimeHub access has not been granted'; end if;
  update public.timehub_attendance set break_seconds=break_seconds+greatest(0,floor(extract(epoch from(now()-break_started_at)))::integer),break_started_at=null,updated_at=now()
  where user_id=auth.uid() and attendance_date=public.timehub_local_date() and check_out_at is null and break_started_at is not null;
  if not found then raise exception 'There is no active break to end'; end if;
end;
$$;
create or replace function public.timehub_check_out()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_timehub_permission(auth.uid(),'own') then raise exception 'TimeHub access has not been granted'; end if;
  update public.timehub_attendance set
    break_seconds=break_seconds+case when break_started_at is null then 0 else greatest(0,floor(extract(epoch from(now()-break_started_at)))::integer) end,
    break_started_at=null,check_out_at=now(),updated_at=now()
  where user_id=auth.uid() and attendance_date=public.timehub_local_date() and check_out_at is null;
  if not found then raise exception 'There is no active check-in to check out'; end if;
end;
$$;
revoke all on function public.timehub_check_in() from public;
revoke all on function public.timehub_start_break() from public;
revoke all on function public.timehub_end_break() from public;
revoke all on function public.timehub_check_out() from public;
grant execute on function public.timehub_check_in(),public.timehub_start_break(),public.timehub_end_break(),public.timehub_check_out() to authenticated;

-- Durable outbox: events are recorded by triggers and delivered by a secured Edge Function.
create table if not exists public.notification_outbox (
  id uuid primary key default gen_random_uuid(),
  recipient_email text not null,
  event_type text not null,
  payload jsonb not null default '{}'::jsonb,
  status text not null default 'pending' check(status in ('pending','sending','sent','failed')),
  attempts integer not null default 0,
  claimed_at timestamptz,
  dedupe_key text not null unique,
  last_error text,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
alter table public.notification_outbox add column if not exists claimed_at timestamptz;
alter table public.notification_outbox enable row level security;
drop policy if exists "admins read notification history" on public.notification_outbox;
create policy "admins read notification history" on public.notification_outbox for select to authenticated
  using (public.is_workspace_admin());
revoke all on public.notification_outbox from anon,authenticated;
grant select on public.notification_outbox to authenticated;

create or replace function public.queue_mindtech_notification()
returns trigger language plpgsql security definer set search_path = '' as $$
declare old_row jsonb; new_row jsonb; recipient text; event_name text; detail jsonb; key_value text; actor_label text;
begin
  old_row:=case when tg_op='INSERT' then null else to_jsonb(old) end;
  new_row:=case when tg_op='DELETE' then null else to_jsonb(new) end;
  recipient:=coalesce(new_row->>'email',old_row->>'email');
  event_name:=tg_table_name||'_'||lower(tg_op);
  if tg_table_name='profiles' then
    if tg_op='UPDATE' and coalesce(old_row->>'role','')<>coalesce(new_row->>'role','') then event_name:='user_role_changed';
    elsif tg_op='UPDATE' and coalesce(old_row->>'is_active','true')<>coalesce(new_row->>'is_active','true') then
      event_name:=case when coalesce(new_row->>'is_active','true')='true' then 'user_reactivated' else 'user_deactivated' end;
    elsif tg_op='INSERT' then
      if exists(select 1 from auth.users u where u.id=(new_row->>'id')::uuid and coalesce(u.raw_user_meta_data->>'invited_by_email','')<>'') then event_name:='user_invited';
      else event_name:='user_account_created'; end if;
    elsif tg_op='UPDATE' and coalesce(old_row->>'department','')<>coalesce(new_row->>'department','') then event_name:='user_department_changed';
    elsif tg_op='DELETE' then event_name:='user_removed';
    else return coalesce(new,old);
    end if;
  elsif tg_table_name='department_access' then
    event_name:=case when tg_op='DELETE' then 'department_access_removed' else 'department_access_assigned' end;
  elsif tg_table_name='board_access' then
    event_name:=case when tg_op='DELETE' then 'table_access_removed' when tg_op='UPDATE' then 'table_access_changed' else 'table_access_assigned' end;
  elsif tg_table_name='task_access' then
    event_name:=case when tg_op='DELETE' then 'row_access_removed' when tg_op='UPDATE' then 'row_access_changed' else 'row_access_assigned' end;
  elsif tg_table_name='timehub_access' then
    recipient:=coalesce((select p.email from public.profiles p where p.id=coalesce((new_row->>'user_id')::uuid,(old_row->>'user_id')::uuid)),recipient);
    event_name:=case when tg_op='DELETE' then 'timehub_access_removed' when tg_op='UPDATE' then 'timehub_access_changed' else 'timehub_access_assigned' end;
  elsif tg_table_name='timehub_team_access' then
    recipient:=(select p.email from public.profiles p where p.id=coalesce((new_row->>'employee_user_id')::uuid,(old_row->>'employee_user_id')::uuid));
    event_name:=case when tg_op='DELETE' then 'timehub_team_access_removed' when tg_op='UPDATE' then 'timehub_team_access_changed' else 'timehub_team_access_assigned' end;
  else return coalesce(new,old);
  end if;
  -- A permanent removal cleans up access grants before deleting the Auth user.
  -- Those cleanup events are internal; the user_removed notice is the one email.
  if tg_table_name<>'profiles' and tg_op='DELETE' and exists(
    select 1 from public.profiles p where lower(p.email)=lower(recipient) and not p.is_active
  ) then return coalesce(new,old); end if;
  if recipient is null or recipient='' then return coalesce(new,old); end if;
  key_value:=txid_current()::text||':'||tg_table_name||':'||event_name||':'||coalesce(new_row->>'id',new_row->>'email',new_row->>'user_id',new_row->>'task_id',new_row->>'department_id',new_row->>'employee_user_id',old_row->>'id',old_row->>'email',old_row->>'user_id',old_row->>'task_id',old_row->>'department_id',old_row->>'employee_user_id','');
  select coalesce(nullif(p.full_name,''),p.email,'Workspace administrator') into actor_label
  from public.profiles p where p.id=auth.uid();
  if actor_label is null then
    select coalesce(nullif(p.full_name,''),p.email,'Workspace administrator') into actor_label
    from public.profiles p
    where not p.is_active and p.deactivated_by is not null and (
      lower(p.email)=lower(coalesce(row_data->>'email',row_data->>'employee_email',''))
      or p.id::text in (row_data->>'user_id',row_data->>'owner_id',row_data->>'employee_user_id',row_data->>'manager_user_id')
    ) limit 1;
  end if;
  if tg_table_name='profiles' and tg_op='INSERT' and actor_label is null then
    select u.raw_user_meta_data->>'invited_by_name' into actor_label from auth.users u where u.id=(new_row->>'id')::uuid;
  end if;
  if actor_label is null and tg_table_name='profiles' and tg_op='DELETE' and old_row->>'deactivated_by' is not null then
    select coalesce(nullif(p.full_name,''),p.email,'Workspace administrator') into actor_label
      from public.profiles p where p.id=(old_row->>'deactivated_by')::uuid;
  end if;
  if actor_label is null then actor_label:=case when tg_table_name='profiles' and tg_op='INSERT' then 'Employee self signup' else 'Workspace administrator' end; end if;
  detail:=jsonb_build_object(
    'event',event_name,
    'member_name',coalesce(new_row->>'full_name',old_row->>'full_name',''),
    'role',coalesce(new_row->>'role',old_row->>'role',''),
    'department',coalesce(new_row->>'department',old_row->>'department',
      (select d.name from public.departments d where d.id=coalesce((new_row->>'department_id')::uuid,(old_row->>'department_id')::uuid)),
      (select d.name from public.departments d join public.boards b on b.department_id=d.id where b.id=coalesce((new_row->>'board_id')::uuid,(old_row->>'board_id')::uuid)),
      (select t.department from public.workspace_tasks t where t.id=coalesce(new_row->>'task_id',old_row->>'task_id')),''),
    'table_name',coalesce((select b.name from public.boards b where b.id=coalesce((new_row->>'board_id')::uuid,(old_row->>'board_id')::uuid)),''),
    'task_name',coalesce((select t.title from public.workspace_tasks t where t.id=coalesce(new_row->>'task_id',old_row->>'task_id')),''),
    'employee_name',coalesce((select p.full_name from public.profiles p where p.id=coalesce((new_row->>'employee_user_id')::uuid,(old_row->>'employee_user_id')::uuid)),''),
    'actor_email',coalesce((select p.email from public.profiles p where p.id=auth.uid()),(select u.raw_user_meta_data->>'invited_by_email' from auth.users u where u.id=(new_row->>'id')::uuid),''),
    'table_email',coalesce(new_row->>'email',old_row->>'email',''),
    'can_view',coalesce(new_row->>'can_view',old_row->>'can_view',''),
    'can_edit',coalesce(new_row->>'can_edit',old_row->>'can_edit',''),
    'can_add',coalesce(new_row->>'can_add',old_row->>'can_add',''),
    'can_delete',coalesce(new_row->>'can_delete',old_row->>'can_delete',''),
    'actor',coalesce(actor_label,'Workspace administrator'),
    'occurred_at',now()
  );
  insert into public.notification_outbox(recipient_email,event_type,payload,dedupe_key)
  values(recipient,event_name,detail,key_value) on conflict(dedupe_key) do nothing;
  return coalesce(new,old);
end;
$$;
drop trigger if exists queue_profile_notifications on public.profiles;
create trigger queue_profile_notifications after insert or delete or update of role,is_active,department on public.profiles
  for each row execute function public.queue_mindtech_notification();
drop trigger if exists queue_department_access_notifications on public.department_access;
create trigger queue_department_access_notifications after insert or delete on public.department_access
  for each row execute function public.queue_mindtech_notification();
drop trigger if exists queue_board_access_notifications on public.board_access;
create trigger queue_board_access_notifications after insert or update or delete on public.board_access
  for each row execute function public.queue_mindtech_notification();
drop trigger if exists queue_task_access_notifications on public.task_access;
create trigger queue_task_access_notifications after insert or update or delete on public.task_access
  for each row execute function public.queue_mindtech_notification();
drop trigger if exists queue_timehub_access_notifications on public.timehub_access;
create trigger queue_timehub_access_notifications after insert or update or delete on public.timehub_access
  for each row execute function public.queue_mindtech_notification();
drop trigger if exists queue_timehub_team_notifications on public.timehub_team_access;
create trigger queue_timehub_team_notifications after insert or update or delete on public.timehub_team_access
  for each row execute function public.queue_mindtech_notification();

-- Global row snapshots. Actor display values are copied so audit history survives Auth deletion.
create table if not exists public.workspace_audit_events (
  id uuid primary key default gen_random_uuid(),
  table_name text not null,
  operation text not null check(operation in ('INSERT','UPDATE','DELETE')),
  record_key jsonb not null,
  before_data jsonb,
  after_data jsonb,
  actor_id uuid references auth.users(id) on delete set null,
  actor_email text not null default '',
  actor_name text not null default 'Workspace member',
  department_name text,
  created_at timestamptz not null default now(),
  restored_at timestamptz,
  restored_by uuid references auth.users(id) on delete set null
);
create index if not exists workspace_audit_events_created_idx on public.workspace_audit_events(created_at desc);
create index if not exists workspace_audit_events_actor_idx on public.workspace_audit_events(actor_id,created_at desc);
alter table public.workspace_audit_events enable row level security;

create or replace function public.capture_workspace_audit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare old_row jsonb; new_row jsonb; row_data jsonb; key_data jsonb; actor_id_value uuid; actor_name_value text; actor_email_value text; department_value text; board_value text;
begin
  old_row:=case when tg_op='INSERT' then null else to_jsonb(old) end;
  new_row:=case when tg_op='DELETE' then null else to_jsonb(new) end;
  row_data:=coalesce(new_row,old_row);
  actor_id_value:=auth.uid();
  if actor_id_value is null and tg_table_name='profiles' and row_data->>'deactivated_by' is not null then
    actor_id_value:=(row_data->>'deactivated_by')::uuid;
  end if;
  if actor_id_value is null then
    select p.deactivated_by into actor_id_value from public.profiles p
    where not p.is_active and p.deactivated_by is not null and (
      lower(p.email)=lower(coalesce(row_data->>'email',row_data->>'employee_email',''))
      or p.id::text in (row_data->>'user_id',row_data->>'owner_id',row_data->>'employee_user_id',row_data->>'manager_user_id')
    ) limit 1;
  end if;
  key_data:=case tg_table_name
    when 'department_access' then jsonb_build_object('department_id',row_data->'department_id','email',row_data->'email')
    when 'board_access' then jsonb_build_object('board_id',row_data->'board_id','email',row_data->'email')
    when 'task_access' then jsonb_build_object('task_id',row_data->'task_id','email',row_data->'email')
    when 'timehub_team_access' then jsonb_build_object('manager_user_id',row_data->'manager_user_id','employee_user_id',row_data->'employee_user_id')
    when 'task_assignees' then jsonb_build_object('task_id',row_data->'task_id','user_id',row_data->'user_id')
    when 'task_dependencies' then jsonb_build_object('task_id',row_data->'task_id','depends_on_task_id',row_data->'depends_on_task_id')
    when 'task_links' then jsonb_build_object('task_id',row_data->'task_id','linked_task_id',row_data->'linked_task_id')
    when 'board_column_preferences' then jsonb_build_object('user_id',row_data->'user_id','board_id',row_data->'board_id')
    when 'report_builder_drafts' then jsonb_build_object('owner_id',row_data->'owner_id')
    when 'member_photos' then jsonb_build_object('user_id',row_data->'user_id')
    when 'timehub_access' then jsonb_build_object('user_id',row_data->'user_id')
    else jsonb_build_object('id',row_data->'id') end;
  board_value:=coalesce(row_data->>'board_id',row_data->>'id');
  department_value:=coalesce(row_data->>'department',row_data->>'department_name');
  if department_value is null and tg_table_name in ('boards','board_columns','board_access') then
    select d.name into department_value from public.boards b left join public.departments d on d.id=b.department_id
    where b.id=(case when tg_table_name='boards' then row_data->>'id' else row_data->>'board_id' end)::uuid;
  elsif department_value is null and tg_table_name in ('workspace_tasks','task_comments','task_assignees','task_dependencies','task_links','task_access') then
    select coalesce(t.department,d.name) into department_value
    from public.workspace_tasks t left join public.boards b on b.id=t.board_id left join public.departments d on d.id=b.department_id
    where t.id=case when tg_table_name='workspace_tasks' then row_data->>'id' else row_data->>'task_id' end;
  elsif department_value is null and tg_table_name='department_access' then
    select d.name into department_value from public.departments d where d.id=(row_data->>'department_id')::uuid;
  end if;
  select coalesce(nullif(p.full_name,''),p.email,'Workspace member'),coalesce(p.email,'')
    into actor_name_value,actor_email_value from public.profiles p where p.id=actor_id_value;
  insert into public.workspace_audit_events(table_name,operation,record_key,before_data,after_data,actor_id,actor_email,actor_name,department_name)
  values(tg_table_name,tg_op,key_data,old_row,new_row,actor_id_value,coalesce(actor_email_value,''),coalesce(actor_name_value,'Workspace member'),department_value);
  return coalesce(new,old);
end;
$$;

do $$ declare t text; begin
  foreach t in array array['profiles','departments','boards','board_columns','workspace_tasks','task_comments','task_assignees','task_dependencies','task_links','department_access','board_access','task_access','saved_views','automation_rules','board_column_preferences','report_builder_drafts','member_photos','timehub_access','timehub_team_access','timehub_attendance'] loop
    execute format('drop trigger if exists capture_workspace_audit on public.%I',t);
    execute format('create trigger capture_workspace_audit after insert or update or delete on public.%I for each row execute function public.capture_workspace_audit()',t);
  end loop;
end $$;

drop policy if exists "members read scoped workspace audit" on public.workspace_audit_events;
create policy "members read scoped workspace audit" on public.workspace_audit_events for select to authenticated
  using (
    public.is_workspace_admin()
    or (public.is_company_workspace_user() and actor_id=auth.uid() and (department_name is null or public.can_access_department(department_name)))
    or (public.is_company_workspace_user() and department_name is not null and public.can_access_department(department_name))
  );
revoke all on public.workspace_audit_events from anon,authenticated;
grant select on public.workspace_audit_events to authenticated;

create or replace function public.restore_workspace_audit_event(target_event uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare e public.workspace_audit_events%rowtype; current_row jsonb; where_one text; where_two text; set_list text; allowed boolean; result_id uuid;
begin
  select * into e from public.workspace_audit_events where id=target_event for update;
  if e.id is null then raise exception 'Audit event was not found'; end if;
  if e.restored_at is not null then raise exception 'This change has already been restored'; end if;
  if e.table_name not in ('profiles','departments','boards','board_columns','workspace_tasks','task_comments','task_assignees','task_dependencies','task_links','department_access','board_access','task_access','saved_views','automation_rules','board_column_preferences','report_builder_drafts','member_photos','timehub_access','timehub_team_access','timehub_attendance') then
    raise exception 'This record type cannot be restored from history';
  end if;
  if e.table_name='profiles' and e.operation<>'UPDATE' then raise exception 'Auth accounts must be managed from Settings; only profile changes can be recovered here'; end if;
  allowed:=public.is_workspace_admin() or e.actor_id=auth.uid();
  if e.table_name in ('profiles','departments','boards','board_access','task_access','department_access','timehub_access','timehub_team_access','automation_rules','member_photos') and not public.is_workspace_admin() then allowed:=false; end if;
  if e.table_name in ('workspace_tasks','task_comments','task_assignees','task_dependencies','task_links','board_columns') and e.department_name is not null and not public.can_access_department(e.department_name) then allowed:=false; end if;
  if e.table_name='timehub_attendance' and (e.before_data->>'user_id'=auth.uid()::text or e.after_data->>'user_id'=auth.uid()::text) and e.actor_id=auth.uid() then allowed:=true; end if;
  if not allowed then raise exception 'You are not authorized to restore this change'; end if;
  select string_agg(format('t.%1$I=(jsonb_populate_record(null::public.%2$I,$1)).%1$I',k,e.table_name), ' and ')
    into where_one from jsonb_object_keys(e.record_key) as keys(k);
  select string_agg(format('t.%1$I=(jsonb_populate_record(null::public.%2$I,$2)).%1$I',k,e.table_name), ' and ')
    into where_two from jsonb_object_keys(e.record_key) as keys(k);
  execute format('select to_jsonb(t) from public.%I t where %s for update',e.table_name,where_one)
    into current_row using e.record_key;
  if e.operation='INSERT' then
    if current_row is distinct from e.after_data then raise exception 'This record changed after the logged action; recovery was stopped to avoid overwriting newer work'; end if;
    execute format('delete from public.%I t where %s',e.table_name,where_one) using e.record_key;
  elsif e.operation='UPDATE' then
    if current_row is distinct from e.after_data then raise exception 'This record changed after the logged action; recovery was stopped to avoid overwriting newer work'; end if;
    if e.table_name='task_comments' and e.before_data->>'author_id' is not null
       and not exists(select 1 from auth.users u where u.id=(e.before_data->>'author_id')::uuid) then
      e.before_data:=jsonb_set(e.before_data,'{author_id}','null'::jsonb);
    end if;
    select string_agg(format('%1$I=(jsonb_populate_record(null::public.%2$I,$1)).%1$I',a.attname,e.table_name),',')
      into set_list
    from pg_attribute a
    where a.attrelid=format('public.%I',e.table_name)::regclass and a.attnum>0 and not a.attisdropped
      and a.attgenerated='' and a.attidentity='' and not (e.record_key ? a.attname);
    if set_list is null then raise exception 'No restorable fields were found'; end if;
    execute format('update public.%I t set %s where %s',e.table_name,set_list,where_two)
      using e.before_data,e.record_key;
  else
    if current_row is not null then raise exception 'A record with this key already exists; recovery was stopped'; end if;
    if e.table_name='task_comments' and e.before_data->>'author_id' is not null
       and not exists(select 1 from auth.users u where u.id=(e.before_data->>'author_id')::uuid) then
      e.before_data:=jsonb_set(e.before_data,'{author_id}','null'::jsonb);
    end if;
    execute format('insert into public.%I select (jsonb_populate_record(null::public.%I,$1)).*',e.table_name,e.table_name)
      using e.before_data;
  end if;
  update public.workspace_audit_events set restored_at=now(),restored_by=auth.uid() where id=e.id;
  begin result_id:=(e.record_key->>'id')::uuid; exception when invalid_text_representation then result_id:=null; end;
  return result_id;
end;
$$;
revoke all on function public.restore_workspace_audit_event(uuid) from public;
grant execute on function public.restore_workspace_audit_event(uuid) to authenticated;

commit;
