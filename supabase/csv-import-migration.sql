-- Import CSV tables atomically without requiring a Task/Title header.
-- Every source cell is retained in workspace_tasks.custom_fields by board column ID.
create or replace function public.import_workspace_csv(
  target_board_id uuid,
  csv_headers jsonb,
  csv_rows jsonb,
  import_key text,
  import_department text default null
)
returns jsonb
language plpgsql volatile security invoker set search_path = '' as $$
declare
  v_header text;
  v_header_index bigint;
  v_column_id uuid;
  v_column_ids uuid[] := array[]::uuid[];
  v_next_position integer;
  v_board_department text;
  v_department text;
  v_task_index integer := -1;
  v_owner_index integer := -1;
  v_status_index integer := -1;
  v_priority_index integer := -1;
  v_due_index integer := -1;
  v_description_index integer := -1;
  v_progress_index integer := -1;
  v_row jsonb;
  v_row_index bigint;
  v_value text;
  v_title text;
  v_owner text;
  v_status text;
  v_priority text;
  v_due date;
  v_progress integer;
  v_custom_fields jsonb;
  v_inserted integer := 0;
  v_row_inserted integer;
begin
  if auth.uid() is null or coalesce(auth.jwt()->>'aal','') <> 'aal2' then
    raise exception 'CSV import requires an authenticated MFA session';
  end if;
  if not exists (select 1 from public.profiles p where p.id=auth.uid() and p.is_active) then
    raise exception 'CSV import requires an active workspace account';
  end if;
  if jsonb_typeof(csv_headers) is distinct from 'array' then
    raise exception 'CSV needs a header row';
  end if;
  if jsonb_array_length(csv_headers)=0 then raise exception 'CSV needs a header row'; end if;
  if jsonb_typeof(csv_rows) is distinct from 'array' then
    raise exception 'CSV has headers but no data rows';
  end if;
  if jsonb_array_length(csv_rows)=0 then raise exception 'CSV has headers but no data rows'; end if;
  if import_key is null or import_key !~ '^[0-9a-f]{64}$' then
    raise exception 'CSV import fingerprint is invalid';
  end if;
  if exists (
    select 1 from jsonb_array_elements(csv_headers) h(value)
    where jsonb_typeof(h.value) <> 'string'
  ) then raise exception 'CSV headers must be text'; end if;
  if (select count(*) from jsonb_array_elements(csv_headers))
       <> (select count(distinct value #>> '{}') from jsonb_array_elements(csv_headers)) then
    raise exception 'CSV contains duplicate headers; rename duplicate headers and retry';
  end if;
  if exists (
    select 1 from jsonb_array_elements(csv_rows) r(value)
    where jsonb_typeof(r.value) is distinct from 'array'
  ) then raise exception 'CSV rows must be arrays'; end if;
  if not exists (
    select 1 from jsonb_array_elements(csv_rows) r(value)
    where exists(select 1 from jsonb_array_elements_text(r.value) c(value) where btrim(c.value)<>'')
  ) then raise exception 'CSV contains no actual data'; end if;

  select d.name into v_board_department
  from public.boards b left join public.departments d on d.id=b.department_id
  where b.id=target_board_id;
  if not found then raise exception 'Choose an existing table before importing a CSV'; end if;
  v_department := coalesce(nullif(btrim(v_board_department),''), nullif(btrim(import_department),''), 'Operations');
  if not public.can_add_board_column(target_board_id) then
    raise exception 'You do not have permission to add columns to this table';
  end if;
  if not public.can_add_task(target_board_id,v_department) then
    raise exception 'You do not have permission to add rows to this table';
  end if;

  select coalesce(max(c.position),-1)+1 into v_next_position
  from public.board_columns c where c.board_id=target_board_id;

  for v_header, v_header_index in
    select h.value #>> '{}', h.ordinality
    from jsonb_array_elements(csv_headers) with ordinality as h(value,ordinality)
    order by h.ordinality
  loop
    select c.id into v_column_id
    from public.board_columns c where c.board_id=target_board_id and c.name=v_header;
    if v_column_id is null then
      insert into public.board_columns(board_id,name,column_type,position,options)
      values(target_board_id,v_header,'text',v_next_position,'[]'::jsonb)
      on conflict (board_id,name) do nothing
      returning id into v_column_id;
      if v_column_id is null then
        select c.id into v_column_id from public.board_columns c
        where c.board_id=target_board_id and c.name=v_header;
      else
        v_next_position := v_next_position + 1;
      end if;
    end if;
    v_column_ids := array_append(v_column_ids,v_column_id);

    if lower(btrim(v_header)) in ('task','title','name') and v_task_index=-1 then v_task_index := v_header_index::integer-1; end if;
    if lower(btrim(v_header)) in ('owner','assignee') and v_owner_index=-1 then v_owner_index := v_header_index::integer-1; end if;
    if lower(btrim(v_header))='status' and v_status_index=-1 then v_status_index := v_header_index::integer-1; end if;
    if lower(btrim(v_header))='priority' and v_priority_index=-1 then v_priority_index := v_header_index::integer-1; end if;
    if lower(btrim(v_header)) in ('due date','due','date') and v_due_index=-1 then v_due_index := v_header_index::integer-1; end if;
    if lower(btrim(v_header)) in ('description','details') and v_description_index=-1 then v_description_index := v_header_index::integer-1; end if;
    if lower(btrim(v_header)) in ('progress','progress (%)') and v_progress_index=-1 then v_progress_index := v_header_index::integer-1; end if;
  end loop;

  for v_row, v_row_index in
    select r.value, r.ordinality
    from jsonb_array_elements(csv_rows) with ordinality as r(value,ordinality)
    order by r.ordinality
  loop
    if jsonb_typeof(v_row) <> 'array' or jsonb_array_length(v_row) <> jsonb_array_length(csv_headers) then
      raise exception 'CSV rows must have the same number of cells as the header row';
    end if;
    if not exists(select 1 from jsonb_array_elements_text(v_row) c(value) where btrim(c.value)<>'') then
      continue;
    end if;

    v_custom_fields := '{}'::jsonb;
    for v_header_index in 1..array_length(v_column_ids,1) loop
      v_value := coalesce(v_row->>(v_header_index-1),'');
      v_custom_fields := v_custom_fields || jsonb_build_object(v_column_ids[v_header_index]::text,v_value);
    end loop;

    v_value := case when v_task_index >= 0 then coalesce(v_row->>v_task_index,'') else '' end;
    v_title := left(coalesce(nullif(btrim(v_value),''),format('Imported row %s',v_row_index)),140);
    v_owner := case when v_owner_index >= 0 then coalesce(nullif(btrim(v_row->>v_owner_index),''),'Unassigned') else 'Unassigned' end;
    v_value := case when v_status_index >= 0 then btrim(coalesce(v_row->>v_status_index,'')) else '' end;
    v_status := case when v_value in ('Not Started','In Progress','Under Review','Blocked','Completed') then v_value else 'Not Started' end;
    v_value := case when v_priority_index >= 0 then btrim(coalesce(v_row->>v_priority_index,'')) else '' end;
    v_priority := case when v_value in ('P1','P2','P3') then v_value else 'P2' end;
    v_due := null;
    if v_due_index >= 0 and nullif(btrim(v_row->>v_due_index),'') is not null then
      begin v_due := btrim(v_row->>v_due_index)::date; exception when others then v_due := null; end;
    end if;
    v_progress := 0;
    if v_progress_index >= 0 and nullif(btrim(v_row->>v_progress_index),'') is not null then
      begin v_progress := least(100,greatest(0,round((v_row->>v_progress_index)::numeric)::integer)); exception when others then v_progress := 0; end;
    end if;

    insert into public.workspace_tasks(
      id,board_id,title,department,owner,status,priority,due,description,progress,custom_fields,created_by
    ) values (
      format('csv:%s:%s:%s',target_board_id,import_key,v_row_index),
      target_board_id,
      v_title,
      v_department,
      v_owner,
      v_status,
      v_priority,
      v_due,
      case when v_description_index >= 0 then coalesce(v_row->>v_description_index,'') else '' end,
      v_progress,
      v_custom_fields,
      auth.uid()
    ) on conflict (id) do nothing;
    get diagnostics v_row_inserted = row_count;
    v_inserted := v_inserted + v_row_inserted;
  end loop;

  return jsonb_build_object(
    'inserted_rows',v_inserted,
    'column_ids',to_jsonb(v_column_ids)
  );
end;
$$;

revoke all on function public.import_workspace_csv(uuid,jsonb,jsonb,text,text) from public, anon;
grant execute on function public.import_workspace_csv(uuid,jsonb,jsonb,text,text) to authenticated;


