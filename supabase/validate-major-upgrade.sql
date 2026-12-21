-- Read-only deployment validation. Run after all workspace migrations and the
-- manage-user / process-notification-outbox functions have been deployed.
-- Raises an exception when the database does not match the upgraded app.
do $$
declare
  missing_objects text[];
  unsafe_functions text[];
  uncovered_tables text[];
  missing_triggers text[];
begin
  select array_agg(required.name order by required.name) into missing_objects
  from unnest(array[
    'task_access','board_column_preferences','timehub_access','timehub_team_access',
    'timehub_attendance','notification_outbox','workspace_audit_events'
  ]) as required(name)
  where to_regclass('public.' || required.name) is null;
  if missing_objects is not null then
    raise exception 'Upgrade validation: missing tables: %', array_to_string(missing_objects, ', ');
  end if;

  select array_agg(required.name order by required.name) into uncovered_tables
  from unnest(array[
    'profiles','departments','board_access','boards','board_columns','workspace_tasks',
    'saved_views','task_access','board_column_preferences','timehub_access',
    'timehub_team_access','timehub_attendance','notification_outbox','workspace_audit_events'
  ]) as required(name)
  join pg_class c on c.oid=to_regclass('public.' || required.name)
  where not c.relrowsecurity;
  if uncovered_tables is not null then
    raise exception 'Upgrade validation: RLS is disabled on: %', array_to_string(uncovered_tables, ', ');
  end if;

  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='profiles' and column_name='is_active'
  ) then
    raise exception 'Upgrade validation: profiles.is_active is missing';
  end if;

  select array_agg(required.name order by required.name) into unsafe_functions
  from (values
    ('can_access_department(text)'),
    ('has_explicit_board_access(uuid)'),
    ('can_access_board(uuid)'),
    ('can_access_task(text)'),
    ('can_add_task(uuid,text)'),
    ('can_manage_board_columns(uuid)'),
    ('can_add_board_column(uuid)'),
    ('can_edit_board_column(uuid)'),
    ('can_delete_board_column(uuid)'),
    ('can_edit_task(text)'),
    ('can_delete_task(text)')
  ) as required(name)
  where not exists (
    select 1 from pg_proc p
    where p.oid=to_regprocedure('public.' || required.name)
      and pg_get_functiondef(p.oid) like '%aal2%'
      and pg_get_functiondef(p.oid) like '%is_active%'
  );
  if unsafe_functions is not null then
    raise exception 'Upgrade validation: MFA / active-account checks missing from: %', array_to_string(unsafe_functions, ', ');
  end if;

  if not exists (
    select 1 from pg_proc p
    where p.oid='public.queue_mindtech_notification()'::regprocedure
      and pg_get_functiondef(p.oid) not like '%row_data->%'
  ) then
    raise exception 'Upgrade validation: notification trigger contains an unresolved row_data reference';
  end if;

  select array_agg(required.name order by required.name) into missing_triggers
  from unnest(array['timehub_attendance','workspace_tasks','board_access','task_access']) as required(name)
  where not exists (
    select 1 from pg_trigger t
    where t.tgrelid=to_regclass('public.' || required.name)
      and not t.tgisinternal
      and t.tgfoid in (
        'public.capture_workspace_audit()'::regprocedure,
        'public.record_task_activity()'::regprocedure
      )
  );
  if missing_triggers is not null then
    raise exception 'Upgrade validation: audit triggers missing from: %', array_to_string(missing_triggers, ', ');
  end if;

  if not exists (
    select 1 from pg_trigger t
    where t.tgrelid='public.profiles'::regclass and not t.tgisinternal
      and t.tgfoid='public.queue_mindtech_notification()'::regprocedure
  ) then
    raise exception 'Upgrade validation: profile notification trigger is missing';
  end if;

  if exists (select 1 from unnest(array[
    'timehub_check_in()','timehub_start_break()','timehub_end_break()','timehub_check_out()'
  ]) as fn(signature) where to_regprocedure('public.' || fn.signature) is null) then
    raise exception 'Upgrade validation: one or more TimeHub attendance actions are missing';
  end if;

  if to_regprocedure('public.import_workspace_csv(uuid,jsonb,jsonb,text,text)') is null then
    raise exception 'Upgrade validation: CSV import RPC is missing';
  end if;

  raise notice 'Upgrade validation passed: feature tables, RLS, MFA guards, notification trigger, and audit triggers are present.';
end;
$$;


