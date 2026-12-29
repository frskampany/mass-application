import { ApiError } from './apiError.js';

/**
 * Checks tenant schema readiness without referencing columns that may not yet
 * exist. This lets the application fail closed while staged migrations are
 * pending instead of issuing parish-scoped SQL against the legacy schema.
 */
export async function assertTenantSchema(db, {
  massTypes = false,
  entryLinks = false,
  massTypeDefaults = false,
  entryIdempotency = false,
  parishCreationIdempotency = false,
} = {}) {
  const result = await db.query(
    `SELECT
       pg_catalog.to_regclass('public.parishes') IS NOT NULL AS has_parishes,
       EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema = 'public' AND table_name = 'users'
                 AND column_name = 'parish_id') AS users_have_parish,
       EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema = 'public' AND table_name = 'entries'
                 AND column_name = 'parish_id') AS entries_have_parish,
       pg_catalog.to_regclass('public.invitations') IS NOT NULL AS has_invitations,
       pg_catalog.to_regclass('public.mass_types') IS NOT NULL AS has_mass_types,
       EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema = 'public' AND table_name = 'mass_types'
                 AND column_name = 'parish_id') AS mass_types_have_parish,
       EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema = 'public' AND table_name = 'entries'
                  AND column_name = 'mass_type_id') AS entries_have_mass_type_id,
       EXISTS (SELECT 1 FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = 'mass_types'
                  AND column_name = 'is_default') AS mass_types_have_is_default,
       pg_catalog.to_regclass('public.entry_creation_idempotency') IS NOT NULL AS has_entry_idempotency,
       pg_catalog.to_regclass('public.parish_creation_idempotency') IS NOT NULL AS has_parish_creation_idempotency`
  );
  const schema = result.rows[0] ?? {};
  const ready = schema.has_parishes && schema.users_have_parish &&
    schema.entries_have_parish && schema.has_invitations &&
    (!massTypes || (schema.has_mass_types && schema.mass_types_have_parish)) &&
    (!entryLinks || (schema.mass_types_have_parish && schema.entries_have_mass_type_id)) &&
    (!massTypeDefaults || (schema.has_mass_types && schema.mass_types_have_parish && schema.mass_types_have_is_default)) &&
    (!entryIdempotency || schema.has_entry_idempotency) &&
    (!parishCreationIdempotency || schema.has_parish_creation_idempotency);
  if (!ready) {
    throw new ApiError(
      503,
      'Parish data is temporarily unavailable while the database schema is being prepared',
      'TENANT_SCHEMA_UNAVAILABLE'
    );
  }
  return schema;
}

export function requireParishId(parishId) {
  if (typeof parishId !== 'string' || parishId.length === 0) {
    throw new ApiError(403, 'A parish membership is required for this operation', 'PARISH_MEMBERSHIP_REQUIRED');
  }
}
