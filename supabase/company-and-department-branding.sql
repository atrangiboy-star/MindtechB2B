-- Company and department logos managed only by Super Admins.
create table if not exists public.company_branding (
  id text primary key default 'default' check (id = 'default'),
  logo_data_url text check (logo_data_url is null or char_length(logo_data_url) <= 3000000),
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table if not exists public.department_branding (
  department_id uuid primary key references public.departments(id) on delete cascade,
  logo_data_url text not null check (char_length(logo_data_url) <= 3000000),
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now()
);

insert into public.company_branding(id) values ('default') on conflict (id) do nothing;

alter table public.company_branding enable row level security;
alter table public.department_branding enable row level security;

grant select on public.company_branding to anon, authenticated;
grant insert, update, delete on public.company_branding to authenticated;
grant select, insert, update, delete on public.department_branding to authenticated;

drop policy if exists "anyone can view company logo" on public.company_branding;
create policy "anyone can view company logo"
  on public.company_branding for select to anon, authenticated using (true);

drop policy if exists "super admins insert company logo" on public.company_branding;
create policy "super admins insert company logo"
  on public.company_branding for insert to authenticated
  with check (public.is_super_admin());

drop policy if exists "super admins update company logo" on public.company_branding;
create policy "super admins update company logo"
  on public.company_branding for update to authenticated
  using (public.is_super_admin())
  with check (public.is_super_admin());

drop policy if exists "super admins delete company logo" on public.company_branding;
create policy "super admins delete company logo"
  on public.company_branding for delete to authenticated
  using (public.is_super_admin());

drop policy if exists "company members view department logos" on public.department_branding;
create policy "company members view department logos"
  on public.department_branding for select to authenticated
  using (public.is_company_workspace_user());

drop policy if exists "super admins insert department logos" on public.department_branding;
create policy "super admins insert department logos"
  on public.department_branding for insert to authenticated
  with check (public.is_super_admin());

drop policy if exists "super admins update department logos" on public.department_branding;
create policy "super admins update department logos"
  on public.department_branding for update to authenticated
  using (public.is_super_admin())
  with check (public.is_super_admin());

drop policy if exists "super admins delete department logos" on public.department_branding;
create policy "super admins delete department logos"
  on public.department_branding for delete to authenticated
  using (public.is_super_admin());

comment on table public.company_branding is 'Company-level visual identity displayed across MindTechB2B.';
comment on table public.department_branding is 'Per-department visual identity displayed when a department is selected.';
