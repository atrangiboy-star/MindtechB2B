# MindTechB2B Workspace

Online-only company workspace with department boards, configurable columns, reports, TimeHub, member access controls, audit history, recovery, and notification outbox.

## Keep data and source separate

- GitHub Pages hosts the static application. This repository contains application code and SQL migrations, not workspace records.
- Supabase stores account and workspace data. The browser uses only the project URL and publishable key; never commit the database password, service-role key, Supabase access token, email-provider key, or exported data.
- `.env.local` and generated backup files are ignored by Git.
- The repository is public. Source code and Actions logs are therefore public; never print row contents or credentials in a workflow.
- GitHub Pages serves the compiled static app from this public repository. It does not make the Supabase database public; database access still depends on Supabase Auth and row-level security.

## Upgrade the existing production project

The live site uses the existing Supabase project `MindTechB2B` (`daasbihyzdrkfjlcweqx`). Preserve its existing workspace rows and Auth accounts; do not create a replacement project or point the site to a different database. The dashboard currently has no migration history, so verify the actual tables, columns, functions, and RLS policies before applying SQL. A table's presence alone does not prove that its migration has been applied.

Take a restorable database and Storage backup before changing the production schema. The encrypted GitHub backup workflow needs its database URL, service-role key, and passphrase secrets configured first; the live project currently reports no Supabase-managed backup. Do not run the fresh-project schema file against production.

For a fresh database only, the original setup files are run one at a time in this order:

1. `supabase/schema.sql`
2. `supabase/board-access-migration.sql`
3. `supabase/member-photos-migration.sql`
4. `supabase/role-departments-comments-logs-migration.sql`
5. `supabase/department-board-edit-access-migration.sql`
6. `supabase/department-archive-migration.sql`
7. `supabase/purge-archived-departments.sql`
8. `supabase/aal2-enforcement-migration.sql`
9. `supabase/reports-access-department-scope-migration.sql`
10. `supabase/administrator-workspace-parity-migration.sql`
11. `supabase/major-upgrade-migration.sql`
12. `supabase/post-upgrade-aal2-access-guard-fix.sql`

The sequence above is for an empty database and must not be replayed on production. For production, apply only the migrations confirmed missing from its current schema, in dependency order. The upgrade migration depends on `aal2-enforcement-migration.sql` and `administrator-workspace-parity-migration.sql`; apply `major-upgrade-migration.sql` only after both are present. Keep a record of each successful file outside the database because the dashboard is not tracking migration history. If any migration fails, stop and review the transaction result before continuing.

After the SQL succeeds:

1. Keep the existing Supabase project URL and browser key in GitHub Actions variables. These values are required for the Pages build and should not be changed to a new project.
2. Keep the existing Authentication URL and email-confirmation settings. Confirm authenticator MFA is enabled before enforcing the new AAL2 policies.
3. Deploy `manage-user` and `process-notification-outbox` from `supabase/functions/` to the same project. These functions require the built-in Supabase URL, anon key, and service-role secret.
4. Add `APP_ORIGIN` and `APP_REDIRECT_URL` function secrets/variables if the project does not use the documented defaults.
5. Run `supabase/validate-major-upgrade.sql` after the database migrations. It is read-only and raises an error if required tables, RLS, MFA guards, notification code, or audit triggers are missing.
6. Merge the reviewed app changes to `main`; the Pages workflow builds and deploys from `main`.

## Features in this upgrade

- User deactivate/reactivate/removal controls, department/table permissions, and board column ordering.
- Independent TimeHub attendance and separately granted personal, team, and report permissions.
- Audit snapshots and conflict-checked recovery for supported row and access changes.
- Report builder and saved dashboards scoped to authorized departments.
- Email notification outbox with Edge Functions for delivery.

Email delivery requires a Resend account, a verified sender, and Supabase Function secrets `RESEND_API_KEY` and `MAIL_FROM`. Without those secrets, notices remain queued in the outbox; they are not delivered. Never put these values in the repository or browser build. The bootstrap Super Admin remains `amaan.d@mindtechb2b.com`; do not remove its only active administrator access.

## Disaster recovery

The undo/audit history is not a database backup. Supabase Free projects do not receive automatic database backups, and may pause after a week of low activity. The `Encrypted Supabase disaster-recovery backup` workflow creates a daily export of the `public`, `auth`, and `storage` database schemas plus Storage file objects; it uploads only a GPG-encrypted archive. Treat the free tier as a pilot until backups have been restored successfully and availability requirements are understood.

To enable it, add these GitHub Actions values:

- Variables: `VITE_SUPABASE_URL` (the project URL; this is public browser configuration).
- Secrets: `SUPABASE_DB_URL` (the database connection string), `SUPABASE_SERVICE_ROLE_KEY`, and `BACKUP_PASSPHRASE`.

Use a long, randomly generated backup passphrase and store it in a password manager outside GitHub. The repository is public, so readers can download encrypted workflow artifacts; the passphrase is never stored in the repo or artifact. Public-repository artifact retention is limited to 90 days. Periodically download encrypted backups to a separate private location and verify restoration on a disposable project.

For recovery, create a fresh Supabase project, decrypt an archive in a trusted environment, restore `schema.sql`, then restore `data.sql` with triggers disabled in the same database session. Run `node scripts/restore-storage.mjs` against that project with `RESTORE_STORAGE_DIR` set to the extracted `storage/` folder and its URL/service-role key provided through environment variables. Reconfigure Authentication URLs, MFA, Edge Functions, Function secrets, and Realtime on the recovered project. Do not place plaintext exports in this public repository. The workflow is not considered a verified backup until a restore drill succeeds; GitHub-hosted artifacts on public repositories expire within 90 days, so copy encrypted backups to a separate private location regularly.

For managed daily database backups and longer retention, review the current Supabase plan options before production. Do not delete the source project as a recovery strategy.

## Local development

1. Copy `.env.example` to `.env.local` and replace the placeholders with the new project's URL and publishable key.
2. Run `npm ci`.
3. Run `npm run dev`.
4. Run `npm run build` to type-check and create the production bundle.

