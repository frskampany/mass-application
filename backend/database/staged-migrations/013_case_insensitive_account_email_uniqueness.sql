-- Mass Register staged migration 013: case-insensitive account email uniqueness.
-- Requires protected ownership and password-reset migration 012.
-- No account data is changed; existing case-folded collisions fail closed.

BEGIN;
SET LOCAL search_path TO pg_catalog, public;

GRANT mass_register_reconciliation_owner TO CURRENT_USER WITH INHERIT FALSE, SET TRUE;
GRANT SELECT, INSERT ON TABLE public.staged_migration_completions TO mass_register_reconciliation_owner;
SET LOCAL ROLE mass_register_reconciliation_owner;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.staged_migration_completions
    WHERE migration_key = '012_password_reset_tokens'
  ) THEN
    RAISE EXCEPTION 'Migration 013 requires successful completion of migration 012';
  END IF;

  IF EXISTS (
    SELECT pg_catalog.lower(email)
    FROM public.users
    GROUP BY pg_catalog.lower(email)
    HAVING COUNT(*) > 1
  ) THEN
    RAISE EXCEPTION 'Migration 013 found duplicate accounts after case-insensitive email normalization; reconcile accounts before applying';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_indexes
    WHERE schemaname = 'public'
      AND indexname = 'users_email_lower_unique_idx'
  ) THEN
    RAISE EXCEPTION 'Migration 013 index already exists without its completion marker; inspect before applying';
  END IF;
END
$$;

CREATE UNIQUE INDEX users_email_lower_unique_idx
  ON public.users (pg_catalog.lower(email));

INSERT INTO public.staged_migration_completions(migration_key, completed_at)
VALUES ('013_case_insensitive_account_email_uniqueness', pg_catalog.now());

RESET ROLE;
REVOKE SELECT, INSERT ON TABLE public.staged_migration_completions FROM mass_register_reconciliation_owner;
REVOKE mass_register_reconciliation_owner FROM CURRENT_USER;
COMMIT;
