-- Safe additive migration. Existing entries and parish-managed types are retained.
begin;
alter table public.mass_entries add column if not exists offered_by text not null default '';
comment on column public.mass_entries.offered_by is 'Person offering the Mass intention';

-- Existing permissions are column-scoped. Grant access to the newly added
-- field while keeping the same authenticated-role boundary and RLS policies.
grant insert (offered_by) on table public.mass_entries to authenticated;
grant update (offered_by) on table public.mass_entries to authenticated;
commit;

-- Default type seeding belongs to first-run parish setup; see app bootstrap seeder.
