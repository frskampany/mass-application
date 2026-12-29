# Mass Register database structure

## Existing application data inspected

The legacy Firebase source data used these Firebase Auth and Cloud Firestore structures (the Flutter client now uses Supabase):

- **Auth:** email/password signup, sign-in, password reset, sign-out, remember-me. Passwords are handled by Firebase Auth, not Firestore.
- **User profile:** name (max 80), email, diocese (max 120), parish (max 120), createdAt, optional notificationToken.
- **Mass entry:** year (four-digit string), month (English month name), date (`YYYY-MM-DD`), type (max 80), remark (max 500), amount (0–10,000,000), celebrated, createdAt.
- **Mass types:** a user's custom type name (max 80); entries store the selected type name as text, not a foreign key.
- **Register years:** array in `users/{uid}/settings/app.years`; current year is used as a fallback.
- **Local settings:** theme and remember-me live in SharedPreferences. They are device-local, not Firestore records.
- **Register/report behavior:** dashboard groups entries by year and month, computes received/celebrated/pending/amount totals, and queries entries by date for the today/tomorrow panel. Reports export monthly/yearly PDF data.
- **Notifications:** the profile model has an optional token field, but the inspected Flutter source does not register or send push notifications. The due panel is derived from entries.

The schema keeps the entry fields and bounds, while introducing parish membership so multiple users can share a parish without making one user's rows globally readable.

## Tables and relationships

| Table | Purpose | Main relationship |
| --- | --- | --- |
| `profiles` | User display name and timestamps. Email/password remain in Supabase Auth; no password is stored here. | One row per `auth.users` user. |
| `parishes` | Parish name, diocese, timezone, creator, timestamps. Blank parish/diocese values are allowed to match the existing optional registration fields. | Has members, register years, mass types, and entries. |
| `parish_memberships` | Joins users to parishes and stores owner/admin/registrar/viewer role. | Composite primary key `(parish_id, user_id)`; both sides reference Auth/parish rows. |
| `parish_register_years` | Register years available to a parish. | Composite primary key `(parish_id, register_year)`. |
| `mass_types` | Parish-level custom type names, shared by authorized parish members. Names are not unique so existing duplicate custom names remain representable. | Belongs to one parish; creator is optional if that Auth user is later removed. |
| `mass_entries` | Mass-intention ledger entries, preserving the current app's fields and validation limits. | Belongs to one parish; creator is optional for retained history if a user is later removed. |
| `push_devices` | Optional one-token-per-device store for a future notification integration. | Belongs to one Auth user. Tokens are private to that user. |

Relationships:

- Supabase Auth user → profile: one-to-one; profile is created by an Auth signup trigger.
- User ↔ parish: many-to-many through `parish_memberships`.
- Parish → years, mass types, mass entries: one-to-many.
- Auth user → created rows: optional audit relationship; removing a user retains ledger/history and nulls the creator where appropriate.
- Push tokens are per user/device, not stored on a shared parish.

## Entry storage and constraints

- `register_year` remains a four-character string; `register_month` remains a full English month; `mass_date` is ISO date text.
- ISO text sorts chronologically with the C collation and preserves the app's four-digit year representation, including `0000`, which PostgreSQL's `date` type does not represent as the same year.
- A check helper validates the date's calendar day (including leap years) and checks that the year/month fields agree with the date.
- `mass_type` remains text instead of referencing `mass_types`, matching the Firestore model and retaining historical labels if a type is renamed or removed.
- `amount` uses `numeric(12,2)`; the entry form accepts up to two decimal places and the existing upper bound is retained.
- `legacy_firestore_id` is optional and unique within a parish when present, to support retryable imports without overwriting entries.

## Indexes

- Membership indexes support lookup by user and by parish/role for RLS and parish switching.
- Entry indexes cover parish/year/month/date queries, parish/date upcoming queries, creator/date, and pending entries by parish/date.
- Mass types use a parish + case-insensitive name index (not a uniqueness rule).
- Year and device indexes support the existing picker and per-user token access.
- Primary keys and unique token/legacy-ID indexes also enforce identity and prevent duplicate imports.

## Growth considerations

The parish-leading indexes support the current year/month/date access patterns and tenant RLS checks. The existing Flutter repository streams every entry for the selected year and computes the ledger summary in Dart; as a parish grows, the app should move long lists to cursor pagination and compute summaries with carefully RLS-safe database queries. The schema does not add partitioning or a public aggregate view before measured need; those changes should follow real row counts and query plans, with RLS still enforced.

## RLS and grants

RLS is enabled on all seven public tables. No policy grants access to `anon`. The app-facing grants are limited to `authenticated`; policies scope each row:

- Profiles: a user reads/updates their own profile; members of the same parish can read colleague display names. Email comes from Supabase Auth, not the profile table.
- Parish: only members can read; owners/admins can update.
- Memberships: users can read their own membership; owners/admins can list and manage non-owner membership roles. Clients cannot create or promote an owner.
- Years, mass types, entries: every parish member can read; owner/admin/registrar can manage. Viewer is read-only. Entries must be attributed to the caller on insert, and parish/creator/created_at identity cannot be rewritten.
- Devices: users can manage only their own tokens.
- `create_parish` is an authenticated-only security-definer RPC with a fixed empty search path. It atomically creates a parish, caller's owner membership, and current year. It cannot join the caller to an existing parish.
- Private security-definer helpers avoid recursive membership RLS. They use fully qualified table/function names and a fixed empty search path.
- `service_role` retains privileged server-side access and bypasses RLS. Its key must never be placed in Flutter.

## App settings not represented as database rows

Theme mode and remember-me are currently local preferences, so they are intentionally not moved into PostgreSQL. The year selector is parish-scoped via `parish_register_years`. The schema includes device tokens for future push support, but there is no notification scheduler/outbox because the current Flutter source does not implement one.

