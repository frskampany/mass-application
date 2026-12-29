-- Safe additive migration. Existing Mass records and their status are preserved.
-- Historical celebrated rows remain NULL because their exact celebration date
-- was not previously recorded and must not be guessed from the received date.
begin;

alter table public.mass_entries
  add column if not exists celebrated_on date;

comment on column public.mass_entries.celebrated_on is
  'Local calendar date on which this Mass intention was celebrated; null means not recorded.';

-- Existing client grants are column-scoped. Permit the app to persist the new
-- date while keeping parish RLS policies unchanged.
grant insert (celebrated_on) on table public.mass_entries to authenticated;
grant update (celebrated_on) on table public.mass_entries to authenticated;

commit;
