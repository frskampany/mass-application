-- Mass Register: initial Supabase/PostgreSQL schema.
-- Run once in a NEW Supabase project. This file does not drop or truncate data.
-- App access is through Supabase Auth + the Data API under the authenticated role.

begin;

create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

-- This integrity helper is declared before mass_entries because its CHECK
-- constraint calls it. Membership-dependent authorization helpers are defined
-- after the core tables, including parish_memberships.

create or replace function private.is_valid_legacy_date(p_date text)
returns boolean
language plpgsql
immutable
set search_path = ''
as $function$
declare
  date_year integer;
  date_month integer;
  date_day integer;
  days_in_month integer;
begin
  if p_date is null or p_date !~ '^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$' then
    return false;
  end if;

  date_year := substring(p_date from 1 for 4)::integer;
  date_month := substring(p_date from 6 for 2)::integer;
  date_day := substring(p_date from 9 for 2)::integer;

  days_in_month := case date_month
    when 4 then 30
    when 6 then 30
    when 9 then 30
    when 11 then 30
    when 2 then case
      when date_year % 400 = 0 or (date_year % 4 = 0 and date_year % 100 <> 0) then 29
      else 28
    end
    else 31
  end;

  return date_day <= days_in_month;
end;
$function$;

-- Core tables

create table public.profiles (
  user_id uuid primary key references auth.users (id) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 80),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.parishes (
  id uuid primary key default gen_random_uuid(),
  name text not null default '' check (char_length(name) <= 120),
  diocese text not null default '' check (char_length(diocese) <= 120),
  timezone text not null default 'Asia/Kolkata',
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.parish_memberships (
  parish_id uuid not null references public.parishes (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  role text not null check (role in ('owner', 'admin', 'registrar', 'viewer')),
  created_at timestamptz not null default now(),
  primary key (parish_id, user_id)
);

create table public.parish_register_years (
  parish_id uuid not null references public.parishes (id) on delete cascade,
  register_year text not null check (register_year ~ '^[0-9]{4}$'),
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (parish_id, register_year)
);

create table public.mass_types (
  id uuid primary key default gen_random_uuid(),
  parish_id uuid not null references public.parishes (id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 80),
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.mass_entries (
  id uuid primary key default gen_random_uuid(),
  parish_id uuid not null references public.parishes (id) on delete cascade,
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  register_year text not null check (register_year ~ '^[0-9]{4}$'),
  register_month text not null check (register_month in (
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December'
  )),
  -- ISO text preserves the app's YYYY-MM-DD values (including year 0000) and
  -- sorts chronologically under the C collation.
  mass_date text collate "C" not null,
  mass_type text not null check (char_length(btrim(mass_type)) between 1 and 80),
  remark text not null default '' check (char_length(remark) <= 500),
  amount numeric(12, 2) not null default 0 check (amount between 0 and 10000000),
  celebrated boolean not null default false,
  celebrated_on date,
  legacy_firestore_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (
    case
      when private.is_valid_legacy_date(mass_date) then
        register_year = substring(mass_date from 1 for 4)
        and register_month = (array[
          'January', 'February', 'March', 'April', 'May', 'June',
          'July', 'August', 'September', 'October', 'November', 'December'
        ])[substring(mass_date from 6 for 2)::integer]
      else false
    end
  )
);

create unique index mass_entries_legacy_id_idx
  on public.mass_entries (parish_id, legacy_firestore_id)
  where legacy_firestore_id is not null;

-- Optional device tokens for future push delivery. The current Flutter app does
-- not register tokens yet; push sending must run in a trusted server function.
create table public.push_devices (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  device_token text not null unique check (char_length(device_token) between 1 and 4096),
  platform text not null check (platform in ('android', 'ios', 'web')),
  device_label text check (device_label is null or char_length(device_label) <= 120),
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Membership-dependent authorization helpers. Define these after all tables
-- they query, particularly public.parish_memberships.

create or replace function private.has_parish_role(
  p_parish_id uuid,
  p_allowed_roles text[] default null
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.parish_memberships as membership
    where membership.parish_id = p_parish_id
      and membership.user_id = (select auth.uid())
      and (p_allowed_roles is null or membership.role = any (p_allowed_roles))
  );
$function$;

create or replace function private.shares_parish_with(p_other_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.parish_memberships as mine
    join public.parish_memberships as theirs using (parish_id)
    where mine.user_id = (select auth.uid())
      and theirs.user_id = p_other_user_id
  );
$function$;

create or replace function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  new.updated_at := pg_catalog.now();
  return new;
end;
$function$;

create or replace function private.protect_mass_entry_identity()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  if new.parish_id is distinct from old.parish_id
     or new.created_by is distinct from old.created_by
     or new.created_at is distinct from old.created_at then
    raise exception 'parish_id, created_by, and created_at cannot be changed';
  end if;
  return new;
end;
$function$;

-- Supabase Auth owns credentials. This creates only a display profile;
-- user metadata is untrusted and is never used for authorization or roles.
create or replace function private.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  candidate_name text;
begin
  candidate_name := pg_catalog.left(
    coalesce(
      nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'name'), ''),
      nullif(pg_catalog.split_part(coalesce(new.email, ''), '@', 1), ''),
      'User'
    ),
    80
  );

  insert into public.profiles (user_id, display_name)
  values (new.id, candidate_name)
  on conflict (user_id) do nothing;

  return new;
end;
$function$;

-- Indexes for app queries, RLS membership checks, and parish expansion

create index parish_memberships_user_id_idx
  on public.parish_memberships (user_id, parish_id);

create index parish_memberships_parish_role_idx
  on public.parish_memberships (parish_id, role, user_id);

create index mass_entries_parish_year_month_date_idx
  on public.mass_entries (parish_id, register_year, register_month, mass_date);

create index mass_entries_parish_date_idx
  on public.mass_entries (parish_id, mass_date);

create index mass_entries_created_by_date_idx
  on public.mass_entries (created_by, mass_date desc);

create index mass_entries_pending_parish_date_idx
  on public.mass_entries (parish_id, mass_date)
  where celebrated = false;

create index mass_types_parish_name_idx
  on public.mass_types (parish_id, lower(name));

create index parish_register_years_year_idx
  on public.parish_register_years (register_year, parish_id);

create index push_devices_user_id_idx
  on public.push_devices (user_id);

-- Parish onboarding RPC creates a parish, owner membership, and current year in
-- one transaction. It does not let clients join another parish or set their role.

create or replace function public.create_parish(
  p_name text,
  p_diocese text default '',
  p_timezone text default 'Asia/Kolkata'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  caller_id uuid := auth.uid();
  selected_timezone text := coalesce(nullif(pg_catalog.btrim(p_timezone), ''), 'Asia/Kolkata');
  new_parish_id uuid;
  current_year text;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if p_name is null or char_length(pg_catalog.btrim(p_name)) > 120 then
    raise exception 'Parish name must be 120 characters or fewer';
  end if;
  if p_diocese is not null and char_length(pg_catalog.btrim(p_diocese)) > 120 then
    raise exception 'Diocese must be 120 characters or fewer';
  end if;
  if not exists (
    select 1 from pg_catalog.pg_timezone_names as zones where zones.name = selected_timezone
  ) then
    raise exception 'Unknown time zone';
  end if;

  insert into public.parishes (name, diocese, timezone, created_by)
  values (coalesce(pg_catalog.btrim(p_name), ''), coalesce(pg_catalog.btrim(p_diocese), ''), selected_timezone, caller_id)
  returning id into new_parish_id;

  insert into public.parish_memberships (parish_id, user_id, role)
  values (new_parish_id, caller_id, 'owner');

  current_year := pg_catalog.to_char(pg_catalog.timezone(selected_timezone, pg_catalog.now()), 'YYYY');
  insert into public.parish_register_years (parish_id, register_year, created_by)
  values (new_parish_id, current_year, caller_id);

  return new_parish_id;
end;
$function$;

-- Updated timestamps and Auth signup profile trigger

create trigger profiles_set_updated_at
  before update on public.profiles
  for each row execute function private.set_updated_at();

create trigger parishes_set_updated_at
  before update on public.parishes
  for each row execute function private.set_updated_at();

create trigger mass_types_set_updated_at
  before update on public.mass_types
  for each row execute function private.set_updated_at();

create trigger mass_entries_protect_identity
  before update on public.mass_entries
  for each row execute function private.protect_mass_entry_identity();

create trigger mass_entries_set_updated_at
  before update on public.mass_entries
  for each row execute function private.set_updated_at();

create trigger push_devices_set_updated_at
  before update on public.push_devices
  for each row execute function private.set_updated_at();

create trigger on_auth_user_created_mass_register
  after insert on auth.users
  for each row execute function private.handle_new_auth_user();

-- RLS helper function grants. The private schema is not intended for the API.

revoke all on function private.has_parish_role(uuid, text[]) from public, anon;
revoke all on function private.shares_parish_with(uuid) from public, anon;
revoke all on function private.is_valid_legacy_date(text) from public, anon;
revoke all on function private.set_updated_at() from public, anon, authenticated;
revoke all on function private.protect_mass_entry_identity() from public, anon, authenticated;
revoke all on function private.handle_new_auth_user() from public, anon, authenticated;
grant execute on function private.has_parish_role(uuid, text[]) to authenticated;
grant execute on function private.shares_parish_with(uuid) to authenticated;
grant execute on function private.is_valid_legacy_date(text) to authenticated;
-- Trigger functions are not API-callable (the private schema is not exposed),
-- but their execute grants allow table triggers to run for these table roles.
grant execute on function private.set_updated_at() to authenticated, service_role;
grant execute on function private.protect_mass_entry_identity() to authenticated, service_role;
-- Trusted import/server jobs can satisfy the mass-date CHECK constraint.
grant usage on schema private to service_role;
grant execute on function private.is_valid_legacy_date(text) to service_role;

revoke all on function public.create_parish(text, text, text) from public, anon;
grant execute on function public.create_parish(text, text, text) to authenticated;

-- Table grants: SQL privileges and RLS policies both apply.

revoke all on table public.profiles, public.parishes, public.parish_memberships,
  public.parish_register_years, public.mass_types, public.mass_entries,
  public.push_devices from public, anon, authenticated;

grant select on table public.profiles to authenticated;
grant update (display_name) on table public.profiles to authenticated;

grant select on table public.parishes to authenticated;
grant update (name, diocese) on table public.parishes to authenticated;

grant select, delete on table public.parish_memberships to authenticated;
grant insert (parish_id, user_id, role), update (role) on table public.parish_memberships to authenticated;
grant select, delete on table public.parish_register_years to authenticated;
grant insert (parish_id, register_year) on table public.parish_register_years to authenticated;
grant select, delete on table public.mass_types to authenticated;
grant update (name) on table public.mass_types to authenticated;
grant insert (parish_id, name) on table public.mass_types to authenticated;
grant select, delete on table public.mass_entries to authenticated;
grant update (
  register_year, register_month, mass_date, mass_type, remark, amount, celebrated, celebrated_on
)
  on table public.mass_entries to authenticated;
grant insert (parish_id, register_year, register_month, mass_date, mass_type, remark, amount, celebrated, celebrated_on)
  on table public.mass_entries to authenticated;
grant select, delete on table public.push_devices to authenticated;
grant update (device_token, platform, device_label, last_seen_at)
  on table public.push_devices to authenticated;
grant insert (device_token, platform, device_label) on table public.push_devices to authenticated;

-- service_role is server-only and bypasses RLS. Never put its key in Flutter.
grant all on table public.profiles, public.parishes, public.parish_memberships,
  public.parish_register_years, public.mass_types, public.mass_entries,
  public.push_devices to service_role;

-- RLS policies

alter table public.profiles enable row level security;
alter table public.parishes enable row level security;
alter table public.parish_memberships enable row level security;
alter table public.parish_register_years enable row level security;
alter table public.mass_types enable row level security;
alter table public.mass_entries enable row level security;
alter table public.push_devices enable row level security;

create policy profiles_select_self_or_parish_colleague
  on public.profiles for select to authenticated
  using (user_id = (select auth.uid()) or (select private.shares_parish_with(user_id)));

create policy profiles_update_self
  on public.profiles for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and char_length(display_name) between 1 and 80);

create policy parishes_select_member
  on public.parishes for select to authenticated
  using ((select private.has_parish_role(id, null)));

create policy parishes_update_admin
  on public.parishes for update to authenticated
  using ((select private.has_parish_role(id, array['owner', 'admin']::text[])))
  with check ((select private.has_parish_role(id, array['owner', 'admin']::text[])));

create policy parish_memberships_select_self_or_admin
  on public.parish_memberships for select to authenticated
  using (
    user_id = (select auth.uid())
    or (select private.has_parish_role(parish_id, array['owner', 'admin']::text[]))
  );

create policy parish_memberships_insert_admin
  on public.parish_memberships for insert to authenticated
  with check (
    role <> 'owner'
    and (select private.has_parish_role(parish_id, array['owner', 'admin']::text[]))
  );

create policy parish_memberships_update_admin
  on public.parish_memberships for update to authenticated
  using (
    role <> 'owner'
    and (select private.has_parish_role(parish_id, array['owner', 'admin']::text[]))
  )
  with check (
    role <> 'owner'
    and (select private.has_parish_role(parish_id, array['owner', 'admin']::text[]))
  );

create policy parish_memberships_delete_admin
  on public.parish_memberships for delete to authenticated
  using (
    role <> 'owner'
    and (select private.has_parish_role(parish_id, array['owner', 'admin']::text[]))
  );

create policy parish_register_years_select_member
  on public.parish_register_years for select to authenticated
  using ((select private.has_parish_role(parish_id, null)));

create policy parish_register_years_insert_editor
  on public.parish_register_years for insert to authenticated
  with check (
    created_by = (select auth.uid())
    and (select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[]))
  );

create policy parish_register_years_delete_editor
  on public.parish_register_years for delete to authenticated
  using ((select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[])));

create policy mass_types_select_member
  on public.mass_types for select to authenticated
  using ((select private.has_parish_role(parish_id, null)));

create policy mass_types_insert_editor
  on public.mass_types for insert to authenticated
  with check (
    created_by = (select auth.uid())
    and (select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[]))
  );

create policy mass_types_update_editor
  on public.mass_types for update to authenticated
  using ((select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[])))
  with check ((select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[])));

create policy mass_types_delete_editor
  on public.mass_types for delete to authenticated
  using ((select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[])));

create policy mass_entries_select_member
  on public.mass_entries for select to authenticated
  using ((select private.has_parish_role(parish_id, null)));

create policy mass_entries_insert_editor
  on public.mass_entries for insert to authenticated
  with check (
    created_by = (select auth.uid())
    and (select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[]))
  );

create policy mass_entries_update_editor
  on public.mass_entries for update to authenticated
  using ((select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[])))
  with check ((select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[])));

create policy mass_entries_delete_editor
  on public.mass_entries for delete to authenticated
  using ((select private.has_parish_role(parish_id, array['owner', 'admin', 'registrar']::text[])));

create policy push_devices_select_self
  on public.push_devices for select to authenticated
  using (user_id = (select auth.uid()));

create policy push_devices_insert_self
  on public.push_devices for insert to authenticated
  with check (user_id = (select auth.uid()));

create policy push_devices_update_self
  on public.push_devices for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

create policy push_devices_delete_self
  on public.push_devices for delete to authenticated
  using (user_id = (select auth.uid()));

commit;

