# MindTechB2B Workspace

MindTechB2B is an online-only project and operations workspace deployed at https://atrangiboy-star.github.io/MindtechB2B/.

## Online services

- GitHub Pages hosts the React application.
- Supabase provides company sign-up, password sign-in, authenticator OTP (TOTP), PostgreSQL data, row-level security, and realtime task updates.
- The Supabase URL and publishable client key are public browser configuration. Database access is controlled by the SQL policies in `supabase/schema.sql`. Never put a Supabase `service_role` key in this repository or the browser app.

## Database setup

Apply the SQL files in this order in the Supabase SQL Editor for the MindTechB2B project:

1. `supabase/schema.sql` (workspace, profiles, departments, boards, tasks, and RLS)
2. `supabase/board-access-migration.sql` (board membership and scoped board/task access)
3. `supabase/member-photos-migration.sql` (private organization profile photos)
4. `supabase/role-departments-comments-logs-migration.sql` (Super Admin/Administrator roles, department grants, per-cell comments, scoped activity logs, and admin-only master tracker access)
5. `supabase/department-board-edit-access-migration.sql` (department-member board and column access)
6. `supabase/department-archive-migration.sql` (department archive/restore and authorized table deletion)
7. `supabase/purge-archived-departments.sql` (permanent deletion of already archived departments)
8. `supabase/aal2-enforcement-migration.sql` (requires verified authenticator OTP for department, board, task, comment, log, and saved-view data access)
9. `supabase/reports-access-department-scope-migration.sql` (saved report builder drafts and department-scoped report access)
10. `supabase/major-upgrade-migration.sql` (inactive account revocation, table/row CRUD permissions, personal column order, independent TimeHub permissions and attendance, notification outbox, immutable author labels, and scoped audit snapshots with conflict-checked recovery)

Apply all migrations in order before launch. The final migration closes an MFA enforcement gap in the database policies; the UI's OTP screen alone is not a data-access boundary.

## Major upgrade Edge Functions

Deploy the two functions after the database migrations:

```sh
supabase functions deploy manage-user --project-ref daasbihyzdrkfjlcweqx
supabase functions deploy process-notification-outbox --project-ref daasbihyzdrkfjlcweqx
```

`manage-user` enforces active-user changes, company invitations, and permanent removal. `process-notification-outbox` sends branded lifecycle/access notices through Resend. Configure `RESEND_API_KEY` and a verified sender address as `MAIL_FROM` in Supabase Function secrets before expecting automated emails:

```sh
supabase secrets set RESEND_API_KEY=your-resend-api-key MAIL_FROM='MindTechB2B <workspace@your-verified-domain>' --project-ref daasbihyzdrkfjlcweqx
```

Without these provider secrets, notices stay in the database outbox and are visible to administrators; no email delivery is claimed. Do not put a Supabase service-role key or email-provider secret in the GitHub repository or browser build.

GitHub Pages deploys only from `main`. Once the migration and functions are ready, merge/push the reviewed source to `main` and check the Pages workflow before handing out the live URL.

In Supabase Authentication URL settings, set the site URL and an allowed redirect URL to:

`https://atrangiboy-star.github.io/MindtechB2B/`

Keep email confirmation enabled. Team members sign up with a company email and password, confirm through their inbox, then set up an authenticator app at first sign-in. The `amaan.d@mindtechb2b.com` account is the bootstrap Super Admin. Other company accounts receive Team Member access until the Super Admin assigns a role or department from Settings.

## Local development

1. Copy `.env.example` to `.env.local`.
2. Run `npm install`.
3. Run `npm run dev`.

`npm run build` type-checks and builds the static site. GitHub Actions injects the public Supabase client configuration during deployment; no repository secrets are required for the publishable key.

