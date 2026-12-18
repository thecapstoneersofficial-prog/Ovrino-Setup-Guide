-- =============================================================================
-- Ovrino Full App | 1_schema.sql | Database installer
-- =============================================================================
-- What it does : Creates the complete Ovrino backend in your Supabase project:
--                tables, read models (views), server functions, triggers,
--                indexes, row-level security on every table, the storage
--                buckets for photos and documents, the payout job, and the
--                default settings and categories.
-- Where to run : Supabase Dashboard > SQL Editor > New query. Paste the whole
--                file and click Run. Run it once, on a new, empty project.
-- Requires     : A Supabase project (PostgreSQL 15 or newer). The script turns
--                on the extensions it needs: pgcrypto, btree_gist, pg_trgm and
--                pg_cron.
-- Safe to run  : The script checks the project first and stops with a clear
--                message if Ovrino is already installed. Everything runs in one
--                transaction: if any statement fails, nothing is created, so
--                you can fix the cause and run it again.
-- Next step    : 2_seed_settings.sql
-- -----------------------------------------------------------------------------
-- Built from the project's migration files 01 to 34 (supabase/sql), in order,
-- without the staging demo data (files 13, 15, 18 and 26 and the demo parts of
-- 19, 21, 27 and 29).
-- =============================================================================

begin;

-- Pre-flight checks: stop early with a readable message instead of a raw error.
do $preflight$
declare
  existing text;
begin
  if current_setting('server_version_num')::int < 150000 then
    raise exception 'Ovrino needs PostgreSQL 15 or newer (this server is %). Create a new Supabase project.', current_setting('server_version');
  end if;
  if to_regclass('auth.users') is null then
    raise exception 'The auth.users table was not found. Run this script in a Supabase project (Dashboard > SQL Editor).';
  end if;
  if to_regclass('storage.buckets') is null then
    raise exception 'Supabase Storage was not found (storage.buckets). Run this script in a Supabase project.';
  end if;
  select string_agg(t, ', ') into existing
  from unnest(array['profiles', 'listings', 'bookings', 'platform_admins', 'platform_settings']) as t
  where to_regclass('public.' || quote_ident(t)) is not null;
  if existing is not null then
    raise exception 'Ovrino is already installed, or these tables already exist: %. Use a new, empty Supabase project.', existing;
  end if;
end
$preflight$;

-- #############################################################################
-- 01_extensions_and_enums.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 01 · Extensions, schemas, enums and shared helpers
-- -----------------------------------------------------------------------------
-- Run order: 01 → 12 on every project. 13 is the optional STAGING demo seed.
-- Every file is idempotent: running it again changes nothing that exists.
-- Paste into the Supabase SQL Editor and run, or apply with `supabase db push`.
-- =============================================================================

-- Extensions --------------------------------------------------------------------
create extension if not exists pgcrypto   with schema extensions;  -- gen_salt/crypt (staging seed)
create extension if not exists btree_gist with schema extensions;  -- range overlap indexes
create extension if not exists pg_trgm    with schema extensions;  -- fuzzy title search

-- Internal schema ---------------------------------------------------------------
-- Helpers and sensitive internal tables live here. Supabase only exposes the
-- `public` schema through the Data API, so nothing in `private` is reachable
-- from the app. Usage is granted so RLS policies can call the helpers.
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to anon, authenticated, service_role;

-- Enums -------------------------------------------------------------------------
-- Values match the strings the FlutterFlow app already uses (camelCase kept).
do $$ begin create type public.account_type as enum ('renter', 'owner'); exception when duplicate_object then null; end $$;
do $$ begin create type public.account_status as enum ('active', 'suspended', 'banned', 'deactivated'); exception when duplicate_object then null; end $$;
do $$ begin create type public.verification_status as enum ('unsubmitted', 'pending', 'approved', 'rejected'); exception when duplicate_object then null; end $$;
do $$ begin create type public.verification_kind as enum ('identity', 'business'); exception when duplicate_object then null; end $$;
do $$ begin create type public.listing_type as enum ('physical', 'service'); exception when duplicate_object then null; end $$;
do $$ begin create type public.listing_status as enum ('draft', 'active', 'paused', 'archived'); exception when duplicate_object then null; end $$;
do $$ begin create type public.moderation_status as enum ('approved', 'flagged', 'removed'); exception when duplicate_object then null; end $$;
do $$ begin create type public.availability_kind as enum ('blocked', 'slot'); exception when duplicate_object then null; end $$;
do $$ begin
  create type public.booking_status as enum (
    'pendingPayment', 'requested', 'accepted', 'declined', 'canceled', 'expired',
    'awaitingHandover', 'active', 'returnPending', 'inspectionPending', 'completed', 'disputed',
    'scheduled', 'inProgress', 'completionPending');
exception when duplicate_object then null; end $$;
do $$ begin create type public.booking_payment_status as enum ('unpaid', 'pending', 'paid', 'partially_refunded', 'refunded'); exception when duplicate_object then null; end $$;
do $$ begin create type public.actor_role as enum ('renter', 'owner', 'system', 'admin'); exception when duplicate_object then null; end $$;
do $$ begin create type public.inspection_type as enum ('handover', 'renter_return', 'return', 'service_completion'); exception when duplicate_object then null; end $$;
do $$ begin create type public.deposit_status as enum ('held', 'released', 'partially_released', 'forfeited', 'refunded'); exception when duplicate_object then null; end $$;
do $$ begin create type public.dispute_status as enum ('open', 'under_review', 'resolved', 'rejected'); exception when duplicate_object then null; end $$;
do $$ begin create type public.payment_status as enum ('pending', 'processing', 'succeeded', 'failed', 'canceled', 'expired', 'refunded', 'partially_refunded'); exception when duplicate_object then null; end $$;
do $$ begin create type public.refund_status as enum ('pending', 'processing', 'succeeded', 'failed', 'canceled'); exception when duplicate_object then null; end $$;
do $$ begin create type public.earning_status as enum ('pending', 'available', 'paid_out', 'reversed'); exception when duplicate_object then null; end $$;
do $$ begin create type public.payout_status as enum ('scheduled', 'processing', 'paid', 'failed', 'canceled'); exception when duplicate_object then null; end $$;
do $$ begin create type public.ticket_status as enum ('open', 'pending', 'resolved', 'closed'); exception when duplicate_object then null; end $$;
do $$ begin create type public.admin_role as enum ('super_admin', 'operations_admin', 'finance_admin', 'support_agent', 'content_moderator'); exception when duplicate_object then null; end $$;
do $$ begin create type public.moderation_target as enum ('user', 'listing', 'review', 'storefront'); exception when duplicate_object then null; end $$;
do $$ begin create type public.moderation_action_type as enum ('warn', 'suspend', 'unsuspend', 'ban', 'hide', 'restore', 'remove'); exception when duplicate_object then null; end $$;
do $$ begin create type public.participant_role as enum ('renter', 'owner', 'support'); exception when duplicate_object then null; end $$;

-- Shared helpers ------------------------------------------------------------------

-- Raises a business error the app can map to a friendly message.
-- PostgREST returns it as HTTP 400 with message = 'OVRINO_<CODE>'.
create or replace function private.fail(p_code text, p_detail text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  raise exception using
    errcode = 'P0001',
    message = 'OVRINO_' || p_code,
    detail  = coalesce(p_detail, ''),
    hint    = 'ovrino';
end;
$$;

-- Reads one platform setting (non-secret). Returns null before file 06 has run.
create or replace function private.setting(p_key text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v jsonb;
begin
  select s.value into v from public.platform_settings s where s.key = p_key;
  return v;
exception when undefined_table then
  return null;
end;
$$;

create or replace function private.setting_text(p_key text, p_default text)
returns text language sql stable set search_path = ''
as $$ select coalesce(private.setting(p_key) #>> '{}', p_default) $$;

create or replace function private.setting_numeric(p_key text, p_default numeric)
returns numeric language sql stable set search_path = ''
as $$ select coalesce((private.setting(p_key) #>> '{}')::numeric, p_default) $$;

create or replace function private.setting_int(p_key text, p_default integer)
returns integer language sql stable set search_path = ''
as $$ select coalesce((private.setting(p_key) #>> '{}')::integer, p_default) $$;

create or replace function private.setting_bool(p_key text, p_default boolean)
returns boolean language sql stable set search_path = ''
as $$ select coalesce((private.setting(p_key) #>> '{}')::boolean, p_default) $$;

-- 'development' | 'staging' | 'production'
create or replace function private.current_environment()
returns text language sql stable set search_path = ''
as $$ select private.setting_text('environment', 'development') $$;

-- 'demo' (simulated payments) | 'live' (real provider)
create or replace function private.payment_mode()
returns text language sql stable set search_path = ''
as $$ select private.setting_text('payment_mode', 'demo') $$;

-- True while 13_demo_seed_data.sql runs; suppresses notification side effects.
create or replace function private.is_seeding()
returns boolean language sql stable set search_path = ''
as $$ select coalesce(current_setting('ovrino.seeding', true), '') = 'on' $$;

-- True for code running as the database owner or the service role (SECURITY
-- DEFINER functions, Edge Functions with the service key, the SQL Editor).
-- Guard triggers are SECURITY INVOKER, so direct app writes are never privileged.
create or replace function private.is_privileged_context()
returns boolean language sql stable set search_path = ''
as $$ select current_user in ('postgres', 'supabase_admin', 'service_role') $$;

-- Safe uuid cast for storage paths and loose input.
create or replace function private.try_uuid(p_text text)
returns uuid
language plpgsql
immutable
set search_path = ''
as $$
begin
  return p_text::uuid;
exception when others then
  return null;
end;
$$;

-- URL-safe slug, used for storefront slugs.
create or replace function private.slugify(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    nullif(trim(both '-' from left(regexp_replace(lower(coalesce(p_text, '')), '[^a-z0-9]+', '-', 'g'), 40)), ''),
    'store')
$$;

-- Records who is acting for the booking history and notification triggers.
create or replace function private.set_actor(p_role public.actor_role, p_reason text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  perform set_config('ovrino.actor_role', p_role::text, true);
  perform set_config('ovrino.actor_id', coalesce((select auth.uid())::text, ''), true);
  perform set_config('ovrino.reason', coalesce(p_reason, ''), true);
end;
$$;

-- #############################################################################
-- 02_profiles_and_authentication.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 02 · Profiles and authentication
-- -----------------------------------------------------------------------------
-- Identity model (rule R2):
--   * One Supabase Auth user = one PERMANENT account type: 'renter' or 'owner'.
--   * The type is read ONCE from sign-up metadata by handle_new_user(). Any
--     other value (including 'admin') yields no customer role.
--   * Master Admin is never an account type; see platform_admins (file 03).
-- Tables:
--   profiles          public identity card (safe fields only)
--   renter_profiles   renter private data (own row only)
--   owner_profiles    owner private business data (own row only)
--   owner_storefronts owner public store (= the app's OwnerProfile struct)
--   verification_requests  identity / business verification submissions
-- RLS is enabled here; policies are defined in file 10.
-- =============================================================================

create table if not exists public.profiles (
  id                  uuid primary key references auth.users (id) on delete cascade,
  account_type        public.account_type,            -- null = staff-only identity
  display_name        text not null default '' check (char_length(display_name) <= 80),
  avatar_url          text check (avatar_url is null or char_length(avatar_url) <= 2048),
  verification_status public.verification_status not null default 'unsubmitted',
  account_status      public.account_status not null default 'active',
  is_demo             boolean not null default false,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
alter table public.profiles enable row level security;
comment on table public.profiles is 'Public identity card for every user. Holds no contact details. account_type is permanent.';

create table if not exists public.renter_profiles (
  user_id           uuid primary key references public.profiles (id) on delete cascade,
  email             text check (email is null or char_length(email) <= 320),
  phone             text check (phone is null or phone ~ '^\+?[0-9]{10,15}$'),
  phone_verified_at timestamptz,
  city              text not null default '' check (char_length(city) <= 120),
  delivery_address  text not null default '' check (char_length(delivery_address) <= 500),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
alter table public.renter_profiles enable row level security;
comment on table public.renter_profiles is 'Private renter data. Visible only to the renter and to admins with users.read.';

create table if not exists public.owner_profiles (
  user_id              uuid primary key references public.profiles (id) on delete cascade,
  email                text check (email is null or char_length(email) <= 320),
  phone                text check (phone is null or phone ~ '^\+?[0-9]{10,15}$'),
  phone_verified_at    timestamptz,
  legal_name           text not null default '' check (char_length(legal_name) <= 160),
  business_type        text not null default 'Rental business' check (char_length(business_type) <= 80),
  registration_type    text check (registration_type is null or registration_type in ('dti', 'sec', 'cda', 'barangay', 'none')),
  registration_number  text check (registration_number is null or char_length(registration_number) <= 60),
  business_address     text not null default '' check (char_length(business_address) <= 500),
  business_verified_at timestamptz,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now()
);
alter table public.owner_profiles enable row level security;
comment on table public.owner_profiles is 'Private owner business data. Visible only to the owner and to admins with users.read.';

create table if not exists public.owner_storefronts (
  owner_id            uuid primary key references public.owner_profiles (user_id) on delete cascade,
  store_name          text not null check (char_length(store_name) between 2 and 80),
  slug                text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  description         text not null default '' check (char_length(description) <= 1000),
  logo_url            text check (logo_url is null or char_length(logo_url) <= 2048),
  cover_url           text check (cover_url is null or char_length(cover_url) <= 2048),
  business_type_label text not null default 'Rental business' check (char_length(business_type_label) <= 80),
  service_area        text not null default '' check (char_length(service_area) <= 160),
  rating_average      numeric(3, 2) not null default 0 check (rating_average between 0 and 5),
  review_count        integer not null default 0 check (review_count >= 0),
  is_published        boolean not null default true,
  moderation_status   public.moderation_status not null default 'approved',
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
alter table public.owner_storefronts enable row level security;
comment on table public.owner_storefronts is 'Public storefront of an owner. owner_id equals the owner''s user id, so a store id and its owner id are the same UUID.';

create table if not exists public.verification_requests (
  id                uuid primary key default gen_random_uuid(),
  user_id           uuid not null references public.profiles (id) on delete cascade,
  kind              public.verification_kind not null default 'identity',
  document_type     text not null check (char_length(document_type) between 2 and 60),
  id_front_path     text,
  id_back_path      text,
  selfie_path       text,
  business_doc_path text,
  contact_verified  boolean not null default false,
  status            public.verification_status not null default 'pending' check (status <> 'unsubmitted'),
  rejection_reason  text check (rejection_reason is null or char_length(rejection_reason) <= 500),
  reviewed_by       uuid references auth.users (id) on delete set null,
  reviewed_at       timestamptz,
  is_simulated      boolean not null default false,
  submitted_at      timestamptz not null default now(),
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
alter table public.verification_requests enable row level security;
create unique index if not exists verification_requests_one_pending
  on public.verification_requests (user_id) where status = 'pending';
comment on table public.verification_requests is 'Identity/business verification. File paths point to the PRIVATE identity-documents bucket.';

-- -----------------------------------------------------------------------------
-- Sign-up trigger: creates the profile rows for the chosen account type.
-- -----------------------------------------------------------------------------
create or replace function private.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_meta    jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_email   text  := lower(coalesce(new.email, ''));
  v_type    public.account_type;
  v_name    text;
  v_phone   text;
  v_store   text;
  v_is_demo boolean := lower(coalesce(new.email, '')) like '%@ovrino.demo';
begin
  -- Demo identities can never be created in a production project (rule R1).
  if v_is_demo and private.current_environment() = 'production' then
    perform private.fail('DEMO_BLOCKED', 'Demo accounts (@ovrino.demo) cannot be created in production.');
  end if;

  -- Only these two values grant a customer role. Everything else is ignored.
  if v_meta ->> 'account_type' in ('renter', 'owner') then
    v_type := (v_meta ->> 'account_type')::public.account_type;
  end if;

  v_name := left(btrim(coalesce(
    nullif(btrim(v_meta ->> 'display_name'), ''),
    nullif(btrim(v_meta ->> 'full_name'), ''),
    nullif(btrim(v_meta ->> 'name'), ''),
    nullif(split_part(v_email, '@', 1), ''),
    'Ovrino user')), 80);

  v_phone := regexp_replace(coalesce(v_meta ->> 'phone', new.phone, ''), '[^0-9+]', '', 'g');
  if v_phone !~ '^\+?[0-9]{10,15}$' then
    v_phone := null;
  end if;

  insert into public.profiles (id, account_type, display_name, is_demo)
  values (new.id, v_type, v_name, v_is_demo)
  on conflict (id) do nothing;

  if v_type = 'renter' then
    insert into public.renter_profiles (user_id, email, phone)
    values (new.id, nullif(v_email, ''), v_phone)
    on conflict (user_id) do nothing;

  elsif v_type = 'owner' then
    v_store := left(btrim(coalesce(nullif(btrim(v_meta ->> 'business_name'), ''), v_name || ' Rentals')), 80);
    if char_length(v_store) < 2 then
      v_store := 'Ovrino Store';
    end if;

    insert into public.owner_profiles (user_id, email, phone, legal_name, business_type)
    values (new.id, nullif(v_email, ''), v_phone, v_store,
            left(coalesce(nullif(btrim(v_meta ->> 'business_type'), ''), 'Rental business'), 80))
    on conflict (user_id) do nothing;

    insert into public.owner_storefronts (owner_id, store_name, slug, business_type_label)
    values (new.id, v_store,
            private.slugify(v_store) || '-' || substr(replace(new.id::text, '-', ''), 1, 6),
            left(coalesce(nullif(btrim(v_meta ->> 'business_type'), ''), 'Rental business'), 80))
    on conflict (owner_id) do nothing;
  end if;

  return new;
end;
$$;

create or replace trigger on_auth_user_created
  after insert on auth.users
  for each row execute function private.handle_new_user();

-- Keeps the private email copies in sync when a user changes their email.
create or replace function private.sync_user_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := case when new.deleted_at is null then lower(new.email) end;  -- soft-deleted users keep no email copy
begin
  if new.email is distinct from old.email or new.deleted_at is distinct from old.deleted_at then
    update public.renter_profiles set email = v_email where user_id = new.id;
    update public.owner_profiles  set email = v_email where user_id = new.id;
  end if;
  return new;
end;
$$;

create or replace trigger on_auth_user_email_changed
  after update of email, deleted_at on auth.users
  for each row execute function private.sync_user_email();

-- #############################################################################
-- 03_roles_and_permissions.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 03 · Roles, permissions and authorization helpers
-- -----------------------------------------------------------------------------
-- Master Admin is a SEPARATE privileged grant (rule R5):
--   * platform_admins rows can only be written by SECURITY DEFINER admin
--     functions (file 08) or by the database owner in the SQL Editor.
--   * Nothing in sign-up, metadata or the client can create an admin.
--   * Admin checks require MFA (aal2) unless an admin row says otherwise.
-- The helpers below are what every RLS policy uses. They read the caller's
-- server-side profile and grants; client-sent role values are never consulted.
-- =============================================================================

create table if not exists public.platform_admins (
  user_id     uuid primary key references auth.users (id) on delete cascade,
  role        public.admin_role not null,
  is_active   boolean not null default true,
  require_mfa boolean not null default true,
  granted_by  uuid references auth.users (id) on delete set null,
  granted_at  timestamptz not null default now(),
  revoked_at  timestamptz,
  notes       text check (notes is null or char_length(notes) <= 500),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
alter table public.platform_admins enable row level security;
comment on table public.platform_admins is 'Privileged platform administrators. Written only through admin functions or the SQL Editor.';

create table if not exists public.admin_permissions (
  role        public.admin_role not null,
  permission  text not null check (permission ~ '^[a-z_]+\.[a-z_]+$'),
  description text not null default '',
  primary key (role, permission)
);
alter table public.admin_permissions enable row level security;
comment on table public.admin_permissions is 'Which admin role may perform which operation. super_admin implicitly has every permission.';

-- Permission catalog (safe to re-run; edits made later are kept).
insert into public.admin_permissions (role, permission, description) values
  ('operations_admin',  'users.read',            'View user accounts'),
  ('operations_admin',  'users.suspend',         'Suspend, ban or reactivate accounts'),
  ('operations_admin',  'verifications.review',  'Approve or reject identity and business verification'),
  ('operations_admin',  'listings.moderate',     'Flag, remove or restore listings'),
  ('operations_admin',  'storefronts.moderate',  'Hide or restore storefronts'),
  ('operations_admin',  'bookings.read',         'View every booking'),
  ('operations_admin',  'bookings.override',     'Force a booking status with a reason'),
  ('operations_admin',  'disputes.resolve',      'Resolve or reject disputes'),
  ('operations_admin',  'analytics.read',        'View platform analytics'),
  ('operations_admin',  'support.manage',        'Manage support tickets'),
  ('finance_admin',     'payments.read',         'View payments, refunds and webhook events'),
  ('finance_admin',     'payments.refund',       'Issue manual refunds'),
  ('finance_admin',     'payouts.manage',        'Create and record owner payouts'),
  ('finance_admin',     'bookings.read',         'View every booking'),
  ('finance_admin',     'analytics.read',        'View platform analytics'),
  ('support_agent',     'users.read',            'View user accounts'),
  ('support_agent',     'bookings.read',         'View every booking'),
  ('support_agent',     'support.manage',        'Manage support tickets'),
  ('support_agent',     'support.read_messages', 'Read conversations when handling a case'),
  ('support_agent',     'disputes.resolve',      'Resolve or reject disputes'),
  ('content_moderator', 'users.read',            'View user accounts'),
  ('content_moderator', 'listings.moderate',     'Flag, remove or restore listings'),
  ('content_moderator', 'reviews.moderate',      'Hide or restore reviews'),
  ('content_moderator', 'storefronts.moderate',  'Hide or restore storefronts'),
  ('super_admin',       'admins.manage',         'Grant and revoke admin roles'),
  ('super_admin',       'settings.update',       'Change platform settings'),
  ('super_admin',       'audit.read',            'Read the admin audit log')
on conflict (role, permission) do nothing;

-- -----------------------------------------------------------------------------
-- Authorization helpers (used inside RLS policies as `(select private.x())`,
-- which Postgres evaluates once per statement).
-- -----------------------------------------------------------------------------

-- The caller's account type, or null if signed out / no customer role / inactive.
create or replace function private.current_account_type()
returns public.account_type
language sql
stable
security definer
set search_path = ''
as $$
  select p.account_type
  from public.profiles p
  where p.id = (select auth.uid())
    and p.account_status = 'active'
$$;

create or replace function private.is_renter()
returns boolean language sql stable security definer set search_path = ''
as $$ select coalesce(private.current_account_type() = 'renter', false) $$;

create or replace function private.is_owner()
returns boolean language sql stable security definer set search_path = ''
as $$ select coalesce(private.current_account_type() = 'owner', false) $$;

-- Signed in with an active (not suspended/banned/deactivated) profile.
create or replace function private.is_active_user()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid()) and p.account_status = 'active')
$$;

-- Server-side admin check: active grant + role permission + MFA when required.
create or replace function private.has_admin_permission(p_permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.platform_admins a
    where a.user_id = (select auth.uid())
      and a.is_active
      and a.revoked_at is null
      and (not a.require_mfa or coalesce((select auth.jwt()) ->> 'aal', '') = 'aal2')
      and (a.role = 'super_admin'
           or exists (select 1 from public.admin_permissions ap
                      where ap.role = a.role and ap.permission = p_permission)))
$$;

create or replace function private.is_platform_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.platform_admins a
    where a.user_id = (select auth.uid())
      and a.is_active
      and a.revoked_at is null
      and (not a.require_mfa or coalesce((select auth.jwt()) ->> 'aal', '') = 'aal2'))
$$;

-- A store is publicly visible when it is published, not moderated away,
-- and its owner account is active.
create or replace function private.owner_is_public(p_owner_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.owner_storefronts s
    join public.profiles p on p.id = s.owner_id
    where s.owner_id = p_owner_id
      and s.is_published
      and s.moderation_status = 'approved'
      and p.account_status = 'active')
$$;

-- #############################################################################
-- 04_marketplace_tables.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 04 · Marketplace tables
-- -----------------------------------------------------------------------------
-- categories, booking_terms, listings, listing_images, listing_availability,
-- saved_listings. (listing_reviews references bookings, so it is in file 05.)
-- Default categories and the two platform booking-term templates are seeded
-- here because every project needs them; they are not demo data.
-- =============================================================================

create table if not exists public.categories (
  id         uuid primary key default gen_random_uuid(),
  slug       text not null unique check (slug ~ '^[a-z0-9_]{2,40}$'),
  name       text not null check (char_length(name) between 2 and 60),
  icon_name  text not null default 'category' check (char_length(icon_name) <= 60),
  kind       public.listing_type not null default 'physical',
  parent_id  uuid references public.categories (id) on delete restrict,
  image_url  text check (image_url is null or image_url ~ '^https://'),
  tagline    text not null default '' check (char_length(tagline) <= 160),
  sort_order integer not null default 0,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (parent_id is null or parent_id <> id)
);
alter table public.categories enable row level security;
comment on table public.categories is 'Two-level category tree. The app uses slug as the category id.';

create table if not exists public.booking_terms (
  id                        uuid primary key default gen_random_uuid(),
  owner_id                  uuid references public.owner_profiles (user_id) on delete cascade, -- null = platform template
  slug                      text check (slug is null or slug ~ '^[a-z0-9_]{2,40}$'),
  name                      text not null default '' check (char_length(name) <= 80),
  pricing_unit              text not null default 'day' check (pricing_unit in ('day', 'hour', 'event', 'package', 'session', 'night', 'week')),
  minimum_duration          integer not null default 1 check (minimum_duration between 1 and 365),
  deposit_policy            text not null default '' check (char_length(deposit_policy) <= 1000),
  cancellation_policy       text not null default '' check (char_length(cancellation_policy) <= 1000),
  late_policy               text not null default '' check (char_length(late_policy) <= 1000),
  damage_policy             text not null default '' check (char_length(damage_policy) <= 1000),
  handover_instructions     text not null default '' check (char_length(handover_instructions) <= 1000),
  service_policy            text not null default '' check (char_length(service_policy) <= 1000),
  free_cancellation_days    integer not null default 3 check (free_cancellation_days between 0 and 365),
  late_cancellation_penalty text not null default 'one_unit' check (late_cancellation_penalty in ('one_unit', 'retainer', 'none')),
  is_active                 boolean not null default true,
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now()
);
alter table public.booking_terms enable row level security;
create unique index if not exists booking_terms_platform_slug_key
  on public.booking_terms (slug) where owner_id is null;
comment on table public.booking_terms is 'Policy templates. owner_id null = platform default (slug t_rental / t_service). Bookings keep a text snapshot.';

create table if not exists public.listings (
  id                uuid primary key default gen_random_uuid(),
  owner_id          uuid not null references public.owner_storefronts (owner_id) on delete restrict,
  category_id       uuid not null references public.categories (id) on delete restrict,
  terms_id          uuid references public.booking_terms (id) on delete set null,
  type              public.listing_type not null,
  title             text not null check (char_length(title) between 1 and 120),
  description       text not null default '' check (char_length(description) <= 5000),
  condition         text not null default '' check (char_length(condition) <= 60),
  specifications    jsonb not null default '[]'::jsonb check (jsonb_typeof(specifications) = 'array'),
  quantity_total    integer not null default 1 check (quantity_total between 1 and 10000),
  pricing_unit      text not null default 'day' check (pricing_unit in ('day', 'hour', 'event', 'package', 'session', 'night', 'week')),
  base_price        numeric(12, 2) not null default 0 check (base_price >= 0),
  deposit_amount    numeric(12, 2) not null default 0 check (deposit_amount >= 0),
  delivery_fee      numeric(12, 2) check (delivery_fee is null or delivery_fee >= 0), -- null = platform default
  location_label    text not null default '' check (char_length(location_label) <= 160),
  delivery_methods  text[] not null default '{}'
                    check (delivery_methods <@ array['Pickup at owner location', 'Delivery', 'On site', 'At your venue']::text[]),
  status            public.listing_status not null default 'draft',
  moderation_status public.moderation_status not null default 'approved',
  rating_average    numeric(3, 2) not null default 0 check (rating_average between 0 and 5),
  review_count      integer not null default 0 check (review_count >= 0),
  search_vector     tsvector generated always as (
                      setweight(to_tsvector('simple'::regconfig, coalesce(title, '')), 'A') ||
                      setweight(to_tsvector('simple'::regconfig, coalesce(description, '')), 'B') ||
                      setweight(to_tsvector('simple'::regconfig, coalesce(location_label, '')), 'C')) stored,
  published_at      timestamptz,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  check (type = 'physical' or quantity_total = 1)
);
alter table public.listings enable row level security;
comment on table public.listings is 'Rentable items and bookable services. Stock = quantity_total; availability is derived from bookings and owner blocks.';

create table if not exists public.listing_images (
  id           uuid primary key default gen_random_uuid(),
  listing_id   uuid not null references public.listings (id) on delete cascade,
  url          text not null check (url ~ '^https://' and char_length(url) <= 2048),
  storage_path text check (storage_path is null or char_length(storage_path) <= 512), -- set for uploads in listing-images
  sort_order   integer not null default 0,
  is_cover     boolean not null default false,
  alt_text     text not null default '' check (char_length(alt_text) <= 160),
  created_at   timestamptz not null default now()
);
alter table public.listing_images enable row level security;
create unique index if not exists listing_images_one_cover
  on public.listing_images (listing_id) where is_cover;
comment on table public.listing_images is 'Ordered gallery. Exactly one cover per listing. url is always a full https URL.';

create table if not exists public.listing_availability (
  id                 uuid primary key default gen_random_uuid(),
  listing_id         uuid not null references public.listings (id) on delete cascade,
  kind               public.availability_kind not null default 'blocked',
  start_date         date not null,
  end_date           date not null,
  start_at           timestamptz,   -- optional time window (service slots)
  end_at             timestamptz,
  available_quantity integer not null default 0 check (available_quantity >= 0),
  notes              text not null default '' check (char_length(notes) <= 300),
  created_by         uuid references auth.users (id) on delete set null,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  check (end_date >= start_date),
  check (end_date - start_date <= 366),
  check (end_at is null or start_at is null or end_at >= start_at)
);
alter table public.listing_availability enable row level security;
comment on table public.listing_availability is 'kind=blocked caps the units bookable per day at available_quantity (0 = closed). kind=slot is an informational service slot.';

create table if not exists public.saved_listings (
  user_id    uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  listing_id uuid not null references public.listings (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, listing_id)
);
alter table public.saved_listings enable row level security;
comment on table public.saved_listings is 'Renter favorites (the app''s favoritePairs).';

-- -----------------------------------------------------------------------------
-- Default categories (production-safe; existing rows are never overwritten).
-- -----------------------------------------------------------------------------
insert into public.categories (slug, name, icon_name, kind, image_url, tagline, sort_order)
select v.slug, v.name, v.icon, v.kind::public.listing_type,
       'https://images.unsplash.com/photo-' || v.photo || '?w=600&q=75&auto=format&fit=crop',
       v.tagline, v.ord
from (values
  ('cameras',     'Camera & Gear',         'photo_camera', 'physical', '1516035069371-29a1b244cc32', 'Cameras, lenses, lighting and more.',      10),
  ('fashion',     'Fashion',               'checkroom',    'physical', '1566174053879-31528523f8ae', 'Dresses, suits and accessories.',          20),
  ('events',      'Event Supplies',        'celebration',  'physical', '1464366400600-7168b8af9bc3', 'Tables, chairs, tents and decor.',         30),
  ('services',    'Services',              'mic',          'service',  '1475721027785-f74eccf877e2', 'Hosts, DJs, photographers and more.',      40),
  ('tools',       'Tools',                 'handyman',     'physical', '1572981779307-38b8cabb2407', 'Construction, repair and DIY equipment.',  50),
  ('venues',      'Venues',                'apartment',    'physical', '1519167758481-83f550bb49b3', 'Event spaces, studios and function halls.', 60),
  ('electronics', 'Electronics & Gadgets', 'headphones',   'physical', '1505740420928-5e560c06d30e', 'Audio, consoles, projectors and more.',    70),
  ('party',       'Party & Costumes',      'celebration',  'physical', '1530103862676-de8c9debad1d', 'Costumes, props and party packs.',         80)
) as v(slug, name, icon, kind, photo, tagline, ord)
on conflict (slug) do nothing;

insert into public.categories (slug, name, icon_name, kind, parent_id, image_url, tagline, sort_order)
select v.slug, v.name, v.icon, 'service'::public.listing_type,
       (select c.id from public.categories c where c.slug = 'services'),
       'https://images.unsplash.com/photo-' || v.photo || '?w=600&q=75&auto=format&fit=crop',
       v.tagline, v.ord
from (values
  ('svc_host',      'Event Host & Emcee',     'mic_none',          '1516280440614-37939bbacd81', 'Hosts for debuts, weddings and corporate events.', 110),
  ('svc_photo',     'Photography & Video',    'photo_camera',      '1542038784456-1ea8e935640e', 'Event coverage, portraits and highlight films.',   120),
  ('svc_makeup',    'Makeup & Hair',          'brush',             '1487412947147-5cebf100ffc2', 'Bridal, debut and photoshoot styling.',            130),
  ('svc_music',     'DJ & Live Music',        'music_note',        '1470225620780-dba8ba36b745', 'DJs, bands and acoustic sets.',                    140),
  ('svc_catering',  'Catering',               'restaurant',        '1511795409834-ef04bbd61622', 'Buffets, grazing tables and food carts.',          150),
  ('svc_styling',   'Event Styling & Decor',  'local_florist',     '1464366400600-7168b8af9bc3', 'Backdrops, florals and table styling.',            160),
  ('svc_entertain', 'Entertainers & Mascots', 'theater_comedy',    '1493225457124-a3eb161ffa5f', 'Magicians, clowns and mascots for parties.',       170),
  ('svc_tutor',     'Tutoring & Lessons',     'school',            '1522202176988-66273c2fd55f', 'Academic tutors, music and art lessons.',          180),
  ('svc_cleaning',  'Cleaning',               'cleaning_services', '1581578731548-c64695cc6952', 'Home, post-event and move-out cleaning.',          190),
  ('svc_repair',    'Repairs & Handyman',     'handyman',          '1504148455328-c376907d081c', 'Aircon, plumbing, electrical and carpentry.',      200),
  ('svc_fitness',   'Fitness Coaching',       'fitness_center',    '1571019613454-1cb2f99b2d8b', 'Personal trainers and group classes.',             210)
) as v(slug, name, icon, photo, tagline, ord)
on conflict (slug) do nothing;

-- -----------------------------------------------------------------------------
-- Platform booking-term templates (same texts as the app's demo data).
-- -----------------------------------------------------------------------------
insert into public.booking_terms (owner_id, slug, name, pricing_unit, minimum_duration,
  deposit_policy, cancellation_policy, late_policy, damage_policy, handover_instructions,
  service_policy, free_cancellation_days, late_cancellation_penalty)
values
  (null, 't_rental', 'Standard rental terms', 'day', 1,
   'A refundable security deposit is collected with the booking and returned after the owner inspects the item.',
   'Full refund up to 3 days before the rental starts. Later cancellations forfeit one rental day.',
   'A 2-hour grace period applies. After that, one extra rental day is charged per late day.',
   'Repair or replacement costs for damage or missing accessories are deducted from the deposit.',
   'Bring one valid ID at pickup. Check the item and accessories together with the owner.',
   '', 3, 'one_unit'),
  (null, 't_service', 'Standard service terms', 'event', 1,
   'A retainer secures the date and is credited toward the package price.',
   'Full refund up to 7 days before the event. The retainer is kept for later cancellations.',
   'Overtime is billed per extra hour, agreed on site before it starts.',
   '', '',
   'The service is complete once the agreed hours and deliverables are provided. Travel outside the service area may add a fee.',
   7, 'retainer')
on conflict (slug) where owner_id is null do nothing;

-- #############################################################################
-- 05_booking_tables.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 05 · Booking tables
-- -----------------------------------------------------------------------------
-- bookings, booking_status_history, booking_inspections, booking_deposits,
-- disputes, listing_reviews.
-- Clients never write these tables directly: every change goes through the
-- server functions in file 12, which check the actor, the status graph and
-- the money side effects. Capacity is enforced by a trigger (rule R4).
-- =============================================================================

create sequence if not exists public.booking_reference_seq start with 10001;

create table if not exists public.bookings (
  id               uuid primary key default gen_random_uuid(),
  reference_code   text not null unique default ('OVR-' || nextval('public.booking_reference_seq')::text)
                   check (reference_code ~ '^OVR-[0-9]{4,}$'),
  listing_id       uuid not null references public.listings (id) on delete restrict,
  renter_id        uuid not null references public.profiles (id) on delete restrict,
  owner_id         uuid not null references public.owner_storefronts (owner_id) on delete restrict,
  listing_type     public.listing_type not null,
  start_at         timestamptz not null,
  end_at           timestamptz not null,
  start_date       date not null,            -- platform-timezone calendar days (capacity unit)
  end_date         date not null,
  quantity         integer not null default 1 check (quantity between 1 and 10000),
  fulfillment      text not null check (fulfillment in ('Pickup at owner location', 'Delivery', 'On site', 'At your venue')),
  status           public.booking_status not null default 'pendingPayment',
  hold_expires_at  timestamptz,
  payment_status   public.booking_payment_status not null default 'unpaid',
  unit_price       numeric(12, 2) not null check (unit_price >= 0),
  units            integer not null default 1 check (units >= 1),
  subtotal         numeric(12, 2) not null check (subtotal >= 0),
  renter_fee       numeric(12, 2) not null default 0 check (renter_fee >= 0),       -- the app's "Platform fee" line
  owner_commission numeric(12, 2) not null default 0 check (owner_commission >= 0),
  delivery_fee     numeric(12, 2) not null default 0 check (delivery_fee >= 0),     -- paid by the renter
  deposit          numeric(12, 2) not null default 0 check (deposit >= 0),          -- deposit or service retainer
  discount         numeric(12, 2) not null default 0 check (discount >= 0),
  total_due        numeric(12, 2) not null check (total_due >= 0),
  currency         text not null default 'PHP' check (currency ~ '^[A-Z]{3}$'),
  terms_id         uuid references public.booking_terms (id) on delete set null,
  terms_snapshot   text not null default '' check (char_length(terms_snapshot) <= 4000),
  notes            text not null default '' check (char_length(notes) <= 1000),
  canceled_by      uuid references auth.users (id) on delete set null,
  cancel_reason    text check (cancel_reason is null or char_length(cancel_reason) <= 500),
  is_simulated     boolean not null default false,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  check (end_date >= start_date),
  check (end_at >= start_at),
  check (end_date - start_date <= 365),
  check (renter_id <> owner_id),
  check (owner_commission <= subtotal),
  check (total_due = subtotal + renter_fee + delivery_fee + deposit - discount)
);
alter table public.bookings enable row level security;
comment on table public.bookings is 'One reservation of one listing. reference_code (OVR-xxxxx) is the id the app shows and uses.';
comment on column public.bookings.hold_expires_at is 'pendingPayment bookings hold stock only until this time.';

create table if not exists public.booking_status_history (
  id          uuid primary key default gen_random_uuid(),
  booking_id  uuid not null references public.bookings (id) on delete cascade,
  from_status public.booking_status,
  to_status   public.booking_status not null,
  actor_id    uuid references auth.users (id) on delete set null,
  actor_role  public.actor_role not null default 'system',
  reason      text check (reason is null or char_length(reason) <= 500),
  created_at  timestamptz not null default now()
);
alter table public.booking_status_history enable row level security;
comment on table public.booking_status_history is 'Append-only log of every booking status change (written by a trigger).';

create table if not exists public.booking_inspections (
  id                   uuid primary key default gen_random_uuid(),
  booking_id           uuid not null references public.bookings (id) on delete cascade,
  inspection_type      public.inspection_type not null,
  checklist            jsonb not null default '{}'::jsonb check (jsonb_typeof(checklist) = 'object'),
  accessories_complete boolean not null default true,
  condition_text       text not null default '' check (char_length(condition_text) <= 120),
  damage_notes         text not null default '' check (char_length(damage_notes) <= 2000),
  deduction_amount     numeric(12, 2) not null default 0 check (deduction_amount >= 0),
  photo_paths          text[] not null default '{}' check (cardinality(photo_paths) <= 10),
  inspected_by         uuid references auth.users (id) on delete set null,
  status               text not null default 'completed' check (status in ('pending', 'completed')),
  created_at           timestamptz not null default now()
);
alter table public.booking_inspections enable row level security;
comment on table public.booking_inspections is 'Handover, renter return, owner return inspection and service completion checks. Photos live in booking-evidence.';

create table if not exists public.booking_deposits (
  booking_id    uuid primary key references public.bookings (id) on delete cascade,
  amount        numeric(12, 2) not null check (amount >= 0),
  deduction     numeric(12, 2) not null default 0 check (deduction >= 0),
  refund_amount numeric(12, 2) not null default 0 check (refund_amount >= 0),
  status        public.deposit_status not null default 'held',
  reason        text not null default '' check (char_length(reason) <= 500),
  settled_at    timestamptz,
  is_simulated  boolean not null default false,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  check (deduction + refund_amount <= amount)
);
alter table public.booking_deposits enable row level security;
comment on table public.booking_deposits is 'Deposit (or service retainer) held for a booking and how it was settled.';

create table if not exists public.disputes (
  id             uuid primary key default gen_random_uuid(),
  booking_id     uuid not null references public.bookings (id) on delete cascade,
  reporter_id    uuid not null references public.profiles (id) on delete restrict,
  type           text not null check (char_length(type) between 2 and 60),
  description    text not null check (char_length(description) between 10 and 4000),
  evidence_paths text[] not null default '{}' check (cardinality(evidence_paths) <= 10),
  status         public.dispute_status not null default 'open',
  owner_response text check (owner_response is null or char_length(owner_response) <= 2000),
  resolution     text check (resolution is null or char_length(resolution) <= 2000),
  resolved_by    uuid references auth.users (id) on delete set null,
  resolved_at    timestamptz,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
alter table public.disputes enable row level security;
comment on table public.disputes is 'Issues raised on a booking (Report Issue). Evidence lives in booking-evidence.';

create table if not exists public.listing_reviews (
  id                 uuid primary key default gen_random_uuid(),
  booking_id         uuid not null unique references public.bookings (id) on delete cascade,
  listing_id         uuid not null references public.listings (id) on delete cascade,
  author_id          uuid not null references public.profiles (id) on delete restrict,
  owner_id           uuid not null references public.owner_storefronts (owner_id) on delete cascade,
  stars              smallint not null check (stars between 1 and 5),
  comment            text not null check (char_length(comment) between 5 and 2000),
  owner_response     text check (owner_response is null or char_length(owner_response) <= 2000),
  owner_responded_at timestamptz,
  is_visible         boolean not null default true,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
alter table public.listing_reviews enable row level security;
comment on table public.listing_reviews is 'One review per completed booking, written by its renter. Ratings on listings and stores are kept by a trigger.';

-- -----------------------------------------------------------------------------
-- Helpers used by RLS policies and the capacity trigger.
-- -----------------------------------------------------------------------------

-- Statuses that hold stock. pendingPayment holds only until its hold expires.
create or replace function private.booking_holds_stock(p_status public.booking_status, p_hold_expires_at timestamptz)
returns boolean
language sql
stable
set search_path = ''
as $$
  select case
    when p_status = 'pendingPayment' then coalesce(p_hold_expires_at > now(), false)
    else p_status in ('requested', 'accepted', 'awaitingHandover', 'active', 'returnPending',
                      'inspectionPending', 'completionPending', 'disputed', 'scheduled', 'inProgress')
  end
$$;

-- True when the caller has ever booked the listing (renters keep seeing the
-- listings in their booking history even after the owner pauses them).
create or replace function private.has_booked_listing(p_listing_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.bookings b
    where b.listing_id = p_listing_id
      and b.renter_id = (select auth.uid()))
$$;

-- True when the caller is the renter or the owner of the booking.
create or replace function private.is_booking_party(p_booking_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.bookings b
    where b.id = p_booking_id
      and (select auth.uid()) in (b.renter_id, b.owner_id))
$$;

-- #############################################################################
-- 06_payment_tables.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 06 · Payments and finance
-- -----------------------------------------------------------------------------
-- platform_settings, payment_methods, payment_transactions, payment_refunds,
-- owner_payout_accounts, owner_payouts, owner_earnings, plus two internal
-- tables in the non-exposed `private` schema: payment_webhook_events and
-- payout_account_secrets.
--
-- RULE R3: payment API keys and webhook secrets NEVER live in the database.
-- They are Edge Function secrets. platform_settings rejects secret-looking
-- values (see the guard trigger in file 12).
-- =============================================================================

create table if not exists public.platform_settings (
  key         text primary key check (key ~ '^[a-z][a-z0-9_]{1,63}$'),
  value       jsonb not null,
  is_public   boolean not null default false,
  description text not null default '' check (char_length(description) <= 300),
  updated_by  uuid references auth.users (id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
alter table public.platform_settings enable row level security;
comment on table public.platform_settings is 'Non-secret platform configuration. Public rows are readable by the app. Never store keys here.';

insert into public.platform_settings (key, value, is_public, description) values
  ('environment',              '"development"',  false, 'development | staging | production. Production blocks demo data.'),
  ('payment_mode',             '"demo"',         true,  'demo = simulated payments (no money moves) | live = real provider via Edge Functions.'),
  ('renter_fee_rate',          '0.05',           true,  'Platform fee added to the renter total, as a fraction of the subtotal.'),
  ('owner_commission_rate',    '0.05',           true,  'Commission deducted from the owner payout, as a fraction of the subtotal.'),
  ('delivery_fee',             '150',            true,  'Default delivery fee (PHP) paid by the renter when fulfillment is Delivery.'),
  ('delivery_fee_recipient',   '"owner"',        false, 'Who earns the delivery fee: owner | platform.'),
  ('currency',                 '"PHP"',          true,  'ISO currency code for every amount.'),
  ('timezone',                 '"Asia/Manila"',  true,  'Calendar days for availability are counted in this timezone.'),
  ('hold_minutes',             '15',             true,  'How long checkout holds stock before payment must complete.'),
  ('max_active_holds',         '3',              false, 'Unpaid checkouts one renter may hold at the same time.'),
  ('max_booking_days',         '90',             true,  'Longest rental range allowed in one booking.'),
  ('payout_hold_days',         '3',              true,  'Days after completion before earnings become available for payout.'),
  ('require_verified_renter',  'true',           true,  'Renters must have approved verification before booking.'),
  ('require_verified_owner',   'true',           true,  'Owners must have approved verification before publishing.'),
  ('require_phone_verification','false',         true,  'Ask for an SMS code after sign-up (needs an SMS provider in Supabase Auth).'),
  ('support_email',            '""',             true,  'Shown on the Support page.')
on conflict (key) do nothing;

create table if not exists public.payment_methods (
  id                    uuid primary key default gen_random_uuid(),
  user_id               uuid not null references public.profiles (id) on delete cascade,
  provider              text not null check (provider ~ '^[a-z0-9_]{2,32}$'),
  method_type           text not null check (method_type in ('gcash', 'maya', 'card', 'online_banking', 'qrph', 'grab_pay', 'other')),
  display_label         text not null check (char_length(display_label) between 2 and 60 and display_label !~ '[0-9]{7,}'),
  provider_customer_ref text check (provider_customer_ref is null or char_length(provider_customer_ref) <= 200),
  provider_method_ref   text check (provider_method_ref is null or char_length(provider_method_ref) <= 200),
  is_default            boolean not null default false,
  is_simulated          boolean not null default false,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  unique (user_id, provider, method_type)
);
alter table public.payment_methods enable row level security;
comment on table public.payment_methods is 'Display-only saved methods (the app''s linkedMethods). Never card numbers, CVV or full account numbers.';

create table if not exists public.payment_transactions (
  id                    uuid primary key default gen_random_uuid(),
  booking_id            uuid not null references public.bookings (id) on delete restrict,
  payer_id              uuid not null references public.profiles (id) on delete restrict,
  owner_id              uuid not null references public.owner_storefronts (owner_id) on delete restrict,
  provider              text not null check (provider ~ '^[a-z0-9_]{2,32}$'),
  method_type           text not null check (method_type in ('gcash', 'maya', 'card', 'online_banking', 'qrph', 'grab_pay', 'other')),
  amount                numeric(12, 2) not null check (amount > 0),
  currency              text not null default 'PHP' check (currency ~ '^[A-Z]{3}$'),
  status                public.payment_status not null default 'pending',
  idempotency_key       text not null check (char_length(idempotency_key) between 8 and 100),
  provider_checkout_ref text check (provider_checkout_ref is null or char_length(provider_checkout_ref) <= 200),
  provider_payment_ref  text check (provider_payment_ref is null or char_length(provider_payment_ref) <= 200),
  checkout_url          text check (checkout_url is null or checkout_url ~ '^https://'),
  refunded_amount       numeric(12, 2) not null default 0 check (refunded_amount >= 0),
  is_simulated          boolean not null default false,
  failure_code          text check (failure_code is null or char_length(failure_code) <= 100),
  failure_message       text check (failure_message is null or char_length(failure_message) <= 500),
  metadata              jsonb not null default '{}'::jsonb check (jsonb_typeof(metadata) = 'object'),
  paid_at               timestamptz,
  expires_at            timestamptz,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  unique (payer_id, idempotency_key),
  check (refunded_amount <= amount),
  check (is_simulated = (provider = 'demo'))
);
alter table public.payment_transactions enable row level security;
create unique index if not exists payment_transactions_provider_ref_key
  on public.payment_transactions (provider, provider_payment_ref) where provider_payment_ref is not null;
comment on table public.payment_transactions is 'One payment attempt for a booking. provider=demo rows are simulated (no money moved) and rejected in live payment mode.';

create table if not exists public.payment_refunds (
  id                  uuid primary key default gen_random_uuid(),
  transaction_id      uuid not null references public.payment_transactions (id) on delete restrict,
  booking_id          uuid not null references public.bookings (id) on delete restrict,
  amount              numeric(12, 2) not null check (amount > 0),
  reason              text not null check (reason in ('decline', 'cancellation', 'deposit_release', 'dispute', 'admin', 'late_payment', 'expired')),
  status              public.refund_status not null default 'pending',
  provider_refund_ref text check (provider_refund_ref is null or char_length(provider_refund_ref) <= 200),
  idempotency_key     text not null unique check (char_length(idempotency_key) between 8 and 200),
  requested_by        uuid references auth.users (id) on delete set null,
  is_simulated        boolean not null default false,
  failure_message     text check (failure_message is null or char_length(failure_message) <= 500),
  processed_at        timestamptz,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
alter table public.payment_refunds enable row level security;
comment on table public.payment_refunds is 'Refunds against a transaction. Simulated refunds complete instantly; live ones are processed by the bookings-transition Edge Function.';

-- Webhook inbox: internal only (not exposed through the Data API).
create table if not exists private.payment_webhook_events (
  id               uuid primary key default gen_random_uuid(),
  provider         text not null check (provider ~ '^[a-z0-9_]{2,32}$'),
  event_id         text not null check (char_length(event_id) between 1 and 200),
  event_type       text not null check (char_length(event_type) <= 120),
  signature_valid  boolean not null,
  payload          jsonb not null default '{}'::jsonb,
  transaction_id   uuid references public.payment_transactions (id) on delete set null,
  received_at      timestamptz not null default now(),
  processed_at     timestamptz,
  processing_error text,
  unique (provider, event_id)
);
comment on table private.payment_webhook_events is 'Provider webhook events, stored once each (idempotency). Written by the payments-webhook Edge Function.';

create table if not exists public.owner_payout_accounts (
  id            uuid primary key default gen_random_uuid(),
  owner_id      uuid not null references public.owner_profiles (user_id) on delete cascade,
  channel       text not null check (channel in ('bank', 'gcash', 'maya')),
  bank_name     text not null check (char_length(bank_name) between 2 and 80),
  account_name  text not null check (char_length(account_name) between 3 and 120),
  account_last4 text not null check (account_last4 ~ '^[0-9]{4}$'),
  schedule      text not null default 'weekly' check (schedule in ('weekly', 'monthly')),
  is_default    boolean not null default true,
  is_simulated  boolean not null default false,
  verified_at   timestamptz,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
alter table public.owner_payout_accounts enable row level security;
create unique index if not exists owner_payout_accounts_one_default
  on public.owner_payout_accounts (owner_id) where is_default;
comment on table public.owner_payout_accounts is 'Where an owner is paid. Holds only masked data; the encrypted account number is in private.payout_account_secrets.';

-- Encrypted account numbers: written only by the payout-account-upsert Edge
-- Function, which encrypts with a key that exists only in Edge Function secrets.
create table if not exists private.payout_account_secrets (
  payout_account_id         uuid primary key references public.owner_payout_accounts (id) on delete cascade,
  account_number_ciphertext text not null,
  key_version               integer not null default 1,
  created_at                timestamptz not null default now()
);
comment on table private.payout_account_secrets is 'AES-GCM ciphertext of payout account numbers. The database cannot decrypt it.';

create table if not exists public.owner_payouts (
  id                uuid primary key default gen_random_uuid(),
  owner_id          uuid not null references public.owner_profiles (user_id) on delete restrict,
  payout_account_id uuid references public.owner_payout_accounts (id) on delete set null,
  amount            numeric(12, 2) not null check (amount > 0),
  currency          text not null default 'PHP' check (currency ~ '^[A-Z]{3}$'),
  period_start      date,
  period_end        date,
  status            public.payout_status not null default 'scheduled',
  provider          text check (provider is null or provider ~ '^[a-z0-9_]{2,32}$'),
  provider_ref      text check (provider_ref is null or char_length(provider_ref) <= 200),
  is_simulated      boolean not null default false,
  scheduled_for     date,
  paid_at           timestamptz,
  failure_message   text check (failure_message is null or char_length(failure_message) <= 500),
  created_by        uuid references auth.users (id) on delete set null,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  check (period_end is null or period_start is null or period_end >= period_start)
);
alter table public.owner_payouts enable row level security;
comment on table public.owner_payouts is 'Payout batches. Simulated payouts are flagged and never mixed with real ones.';

create table if not exists public.owner_earnings (
  id           uuid primary key default gen_random_uuid(),
  owner_id     uuid not null references public.owner_storefronts (owner_id) on delete restrict,
  booking_id   uuid not null references public.bookings (id) on delete restrict,
  kind         text not null check (kind in ('rental', 'delivery', 'deposit_deduction', 'cancellation_fee', 'adjustment')),
  gross        numeric(12, 2) not null,
  commission   numeric(12, 2) not null default 0 check (commission >= 0),
  net          numeric(12, 2) not null,
  status       public.earning_status not null default 'pending',
  available_at timestamptz,
  payout_id    uuid references public.owner_payouts (id) on delete set null,
  is_simulated boolean not null default false,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  unique (booking_id, kind),
  check (net = gross - commission)
);
alter table public.owner_earnings enable row level security;
comment on table public.owner_earnings is 'Owner ledger. Created when a booking completes (or a late cancellation fee applies); becomes available after payout_hold_days.';

-- #############################################################################
-- 07_messaging_and_notifications.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 07 · Messaging, notifications and support
-- -----------------------------------------------------------------------------
-- conversations, conversation_participants, messages, notifications,
-- support_tickets. Notifications are created only by the server.
-- =============================================================================

create table if not exists public.conversations (
  id                   uuid primary key default gen_random_uuid(),
  renter_id            uuid not null references public.profiles (id) on delete cascade,
  owner_id             uuid not null references public.profiles (id) on delete cascade,
  listing_id           uuid not null references public.listings (id) on delete cascade,
  booking_id           uuid references public.bookings (id) on delete set null,
  -- The app's existing conversation id format: c_<renterId>_<listingId>
  conversation_key     text generated always as ('c_' || renter_id::text || '_' || listing_id::text) stored,
  last_message_at      timestamptz not null default now(),
  last_message_preview text not null default '' check (char_length(last_message_preview) <= 160),
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  unique (renter_id, listing_id),
  check (renter_id <> owner_id)
);
alter table public.conversations enable row level security;
create unique index if not exists conversations_key_key on public.conversations (conversation_key);
comment on table public.conversations is 'One renter-owner thread per listing. conversation_key keeps the app''s existing id format.';

create table if not exists public.conversation_participants (
  conversation_id uuid not null references public.conversations (id) on delete cascade,
  user_id         uuid not null references public.profiles (id) on delete cascade,
  role            public.participant_role not null,
  last_read_at    timestamptz not null default now(),
  is_muted        boolean not null default false,
  joined_at       timestamptz not null default now(),
  primary key (conversation_id, user_id)
);
alter table public.conversation_participants enable row level security;
comment on table public.conversation_participants is 'Per-user thread state. Unread = messages from others after last_read_at.';

create table if not exists public.messages (
  id                uuid primary key default gen_random_uuid(),
  conversation_id   uuid not null references public.conversations (id) on delete cascade,
  sender_id         uuid references public.profiles (id) on delete set null,
  body              text not null check (char_length(btrim(body)) between 1 and 4000),
  is_system         boolean not null default false,
  client_message_id text check (client_message_id is null or char_length(client_message_id) <= 64),
  created_at        timestamptz not null default now()
);
alter table public.messages enable row level security;
create unique index if not exists messages_client_dedupe
  on public.messages (sender_id, client_message_id) where client_message_id is not null;
comment on table public.messages is 'Chat messages. client_message_id de-duplicates retries from a flaky connection.';

create table if not exists public.notifications (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles (id) on delete cascade,
  type        text not null default 'general' check (type ~ '^[a-z_]{2,40}$'),
  title       text not null check (char_length(title) between 1 and 120),
  body        text not null default '' check (char_length(body) <= 500),
  target_type text check (target_type is null or target_type in ('booking', 'conversation', 'listing', 'verification', 'payout', 'dispute', 'support', 'review')),
  target_id   text check (target_id is null or char_length(target_id) <= 200),  -- the id the app navigates with
  is_read     boolean not null default false,
  created_at  timestamptz not null default now()
);
alter table public.notifications enable row level security;
comment on table public.notifications is 'In-app inbox. Inserted only by server functions; users can mark their own as read or delete them.';

create table if not exists public.support_tickets (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  topic       text not null default 'General' check (char_length(topic) between 2 and 60),
  message     text not null check (char_length(message) between 10 and 4000),
  booking_id  uuid references public.bookings (id) on delete set null,
  status      public.ticket_status not null default 'open',
  admin_notes text check (admin_notes is null or char_length(admin_notes) <= 2000),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
alter table public.support_tickets enable row level security;
comment on table public.support_tickets is 'Help requests from the Support page.';

-- True when the caller takes part in the conversation.
create or replace function private.is_conversation_participant(p_conversation_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.conversation_participants cp
    where cp.conversation_id = p_conversation_id
      and cp.user_id = (select auth.uid()))
$$;

-- #############################################################################
-- 08_master_admin_schema.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 08 · Master Admin (prepared, not exposed)
-- -----------------------------------------------------------------------------
-- There is no admin UI or admin sign-up anywhere in the app (rule R5).
-- Every privileged operation is a SECURITY DEFINER function that:
--   1. checks the caller's server-side grant (private.require_admin),
--   2. requires MFA (aal2) unless the admin row opts out,
--   3. writes an append-only audit log row.
-- The FIRST super admin can only be created from the Supabase SQL Editor:
--     select public.provision_first_master_admin('you@yourcompany.com');
-- (The user must already exist in Authentication → Users.)
-- =============================================================================

create table if not exists public.admin_audit_logs (
  id          uuid primary key default gen_random_uuid(),
  admin_id    uuid references auth.users (id) on delete set null,  -- null = SQL Editor / database owner
  action      text not null check (action ~ '^[a-z_]+\.[a-z_]+$'),
  target_type text not null check (char_length(target_type) <= 40),
  target_id   text check (target_id is null or char_length(target_id) <= 200),
  before      jsonb,
  after       jsonb,
  reason      text check (reason is null or char_length(reason) <= 1000),
  created_at  timestamptz not null default now()
);
alter table public.admin_audit_logs enable row level security;
comment on table public.admin_audit_logs is 'Append-only record of every privileged action.';

create table if not exists public.moderation_actions (
  id          uuid primary key default gen_random_uuid(),
  target_type public.moderation_target not null,
  target_id   uuid not null,
  action      public.moderation_action_type not null,
  reason      text not null check (char_length(reason) between 3 and 1000),
  admin_id    uuid references auth.users (id) on delete set null,
  expires_at  timestamptz,
  created_at  timestamptz not null default now()
);
alter table public.moderation_actions enable row level security;
comment on table public.moderation_actions is 'History of suspensions and content moderation.';

-- Audit log is append-only, for everyone. The only permitted change is the
-- automatic "admin_id → null" when an admin's account is deleted (FK set null).
create or replace function private.block_audit_changes()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.admin_id is null and old.admin_id is not null
     and (new.id, new.action, new.target_type, new.target_id, new.before, new.after, new.reason, new.created_at)
         is not distinct from
         (old.id, old.action, old.target_type, old.target_id, old.before, old.after, old.reason, old.created_at) then
    return new;
  end if;
  raise exception using errcode = 'P0001', message = 'OVRINO_APPEND_ONLY', detail = 'The admin audit log cannot be changed or deleted.';
end;
$$;

create or replace trigger admin_audit_logs_append_only
  before update or delete on public.admin_audit_logs
  for each row execute function private.block_audit_changes();

-- -----------------------------------------------------------------------------
-- Internal helpers
-- -----------------------------------------------------------------------------

-- Direct database sessions (SQL Editor, migrations) are the database owner.
-- API requests always arrive as the 'authenticator' session user.
create or replace function private.is_owner_session()
returns boolean language sql stable set search_path = ''
as $$ select session_user in ('postgres', 'supabase_admin') $$;

create or replace function private.require_admin(p_permission text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if private.is_owner_session() then
    return;
  end if;
  if not private.has_admin_permission(p_permission) then
    perform private.fail('NOT_ALLOWED', format('This action needs the %s admin permission (and MFA).', p_permission));
  end if;
end;
$$;

create or replace function private.log_admin_action(
  p_action text, p_target_type text, p_target_id text,
  p_before jsonb default null, p_after jsonb default null, p_reason text default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  insert into public.admin_audit_logs (admin_id, action, target_type, target_id, before, after, reason)
  values ((select auth.uid()), p_action, p_target_type, p_target_id, p_before, p_after, nullif(btrim(coalesce(p_reason, '')), ''))
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function private.require_reason(p_reason text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
begin
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    perform private.fail('REASON_REQUIRED', 'Privileged actions need a reason of at least 3 characters.');
  end if;
  return btrim(p_reason);
end;
$$;

-- -----------------------------------------------------------------------------
-- First admin provisioning (SQL Editor only; execute is revoked from API roles)
-- -----------------------------------------------------------------------------
create or replace function public.provision_first_master_admin(p_email text, p_require_mfa boolean default true)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid;
begin
  if not private.is_owner_session() then
    perform private.fail('NOT_ALLOWED', 'Run this only from the Supabase SQL Editor.');
  end if;
  if exists (select 1 from public.platform_admins where role = 'super_admin' and is_active and revoked_at is null) then
    perform private.fail('ALREADY_PROVISIONED', 'A super admin already exists. Use admin_grant_role from an admin session.');
  end if;
  select u.id into v_user from auth.users u where lower(u.email) = lower(btrim(p_email));
  if v_user is null then
    perform private.fail('NOT_FOUND', 'No auth user with that email. Create the user in Authentication → Users first.');
  end if;

  insert into public.platform_admins (user_id, role, is_active, require_mfa, notes)
  values (v_user, 'super_admin', true, p_require_mfa, 'First master admin (SQL Editor provisioning)')
  on conflict (user_id) do update
    set role = 'super_admin', is_active = true, revoked_at = null, require_mfa = excluded.require_mfa, updated_at = now();

  perform private.log_admin_action('admins.provision_first', 'user', v_user::text, null,
    jsonb_build_object('role', 'super_admin', 'require_mfa', p_require_mfa), 'Initial provisioning');
  return format('Super admin granted to %s. MFA required: %s.', lower(btrim(p_email)), p_require_mfa);
end;
$$;

-- -----------------------------------------------------------------------------
-- Admin API for a future dashboard. Each function checks its own permission.
-- -----------------------------------------------------------------------------

create or replace function public.admin_whoami()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'is_admin', a.user_id is not null,
    'role', a.role,
    'mfa_ok', coalesce((select auth.jwt()) ->> 'aal', '') = 'aal2' or not coalesce(a.require_mfa, true),
    'permissions', coalesce((
      select jsonb_agg(distinct ap.permission order by ap.permission)
      from public.admin_permissions ap
      where ap.role = a.role or a.role = 'super_admin'), '[]'::jsonb))
  from (select 1) one
  left join public.platform_admins a
    on a.user_id = (select auth.uid()) and a.is_active and a.revoked_at is null
$$;

create or replace function public.admin_set_account_status(p_user_id uuid, p_status public.account_status, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := private.require_reason(p_reason);
  v_before public.profiles;
begin
  perform private.require_admin('users.suspend');
  select * into v_before from public.profiles where id = p_user_id for update;
  if not found then perform private.fail('NOT_FOUND', 'User not found.'); end if;

  update public.profiles set account_status = p_status where id = p_user_id;
  -- A ban also blocks sign-in at the Auth level.
  update auth.users set banned_until = case when p_status = 'banned' then 'infinity'::timestamptz else null end
  where id = p_user_id;

  insert into public.moderation_actions (target_type, target_id, action, reason, admin_id)
  values ('user', p_user_id,
          case p_status when 'active' then 'unsuspend' when 'banned' then 'ban' else 'suspend' end::public.moderation_action_type,
          v_reason, (select auth.uid()));
  perform private.log_admin_action('users.set_status', 'user', p_user_id::text,
    jsonb_build_object('account_status', v_before.account_status), jsonb_build_object('account_status', p_status), v_reason);
  return jsonb_build_object('user_id', p_user_id, 'account_status', p_status);
end;
$$;

create or replace function public.admin_review_verification(p_request_id uuid, p_decision public.verification_status, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req public.verification_requests;
begin
  perform private.require_admin('verifications.review');
  if p_decision not in ('approved', 'rejected') then
    perform private.fail('INVALID_INPUT', 'Decision must be approved or rejected.');
  end if;
  if p_decision = 'rejected' then perform private.require_reason(p_reason); end if;

  select * into v_req from public.verification_requests where id = p_request_id for update;
  if not found then perform private.fail('NOT_FOUND', 'Verification request not found.'); end if;
  if v_req.status <> 'pending' then perform private.fail('INVALID_STATE', 'This request was already reviewed.'); end if;

  update public.verification_requests
     set status = p_decision, rejection_reason = case when p_decision = 'rejected' then btrim(p_reason) end,
         reviewed_by = (select auth.uid()), reviewed_at = now()
   where id = p_request_id;
  update public.profiles set verification_status = p_decision where id = v_req.user_id;
  if p_decision = 'approved' and v_req.kind = 'business' then
    update public.owner_profiles set business_verified_at = now() where user_id = v_req.user_id;
  end if;

  perform private.notify(v_req.user_id, 'verification',
    case when p_decision = 'approved' then 'Verification approved' else 'Verification needs another look' end,
    case when p_decision = 'approved' then 'Your account is verified. You can now book and publish.'
         else 'Your verification was not approved: ' || btrim(p_reason) end,
    'verification', v_req.id::text);
  perform private.log_admin_action('verifications.review', 'verification_request', p_request_id::text,
    jsonb_build_object('status', v_req.status), jsonb_build_object('status', p_decision), p_reason);
  return jsonb_build_object('request_id', p_request_id, 'status', p_decision);
end;
$$;

create or replace function public.admin_moderate_listing(p_listing_id uuid, p_status public.moderation_status, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := private.require_reason(p_reason);
  v_before public.listings;
begin
  perform private.require_admin('listings.moderate');
  select * into v_before from public.listings where id = p_listing_id for update;
  if not found then perform private.fail('NOT_FOUND', 'Listing not found.'); end if;

  update public.listings set moderation_status = p_status where id = p_listing_id;
  insert into public.moderation_actions (target_type, target_id, action, reason, admin_id)
  values ('listing', p_listing_id,
          case p_status when 'approved' then 'restore' when 'removed' then 'remove' else 'hide' end::public.moderation_action_type,
          v_reason, (select auth.uid()));
  perform private.notify(v_before.owner_id, 'moderation',
    case when p_status = 'approved' then 'Listing restored' else 'Listing hidden by moderation' end,
    format('%s: %s', v_before.title, v_reason), 'listing', p_listing_id::text);
  perform private.log_admin_action('listings.moderate', 'listing', p_listing_id::text,
    jsonb_build_object('moderation_status', v_before.moderation_status), jsonb_build_object('moderation_status', p_status), v_reason);
  return jsonb_build_object('listing_id', p_listing_id, 'moderation_status', p_status);
end;
$$;

create or replace function public.admin_moderate_storefront(p_owner_id uuid, p_status public.moderation_status, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := private.require_reason(p_reason);
  v_before public.owner_storefronts;
begin
  perform private.require_admin('storefronts.moderate');
  select * into v_before from public.owner_storefronts where owner_id = p_owner_id for update;
  if not found then perform private.fail('NOT_FOUND', 'Storefront not found.'); end if;
  update public.owner_storefronts set moderation_status = p_status where owner_id = p_owner_id;
  insert into public.moderation_actions (target_type, target_id, action, reason, admin_id)
  values ('storefront', p_owner_id,
          case p_status when 'approved' then 'restore' when 'removed' then 'remove' else 'hide' end::public.moderation_action_type,
          v_reason, (select auth.uid()));
  perform private.log_admin_action('storefronts.moderate', 'storefront', p_owner_id::text,
    jsonb_build_object('moderation_status', v_before.moderation_status), jsonb_build_object('moderation_status', p_status), v_reason);
  return jsonb_build_object('owner_id', p_owner_id, 'moderation_status', p_status);
end;
$$;

create or replace function public.admin_moderate_review(p_review_id uuid, p_visible boolean, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := private.require_reason(p_reason);
begin
  perform private.require_admin('reviews.moderate');
  update public.listing_reviews set is_visible = p_visible where id = p_review_id;
  if not found then perform private.fail('NOT_FOUND', 'Review not found.'); end if;
  insert into public.moderation_actions (target_type, target_id, action, reason, admin_id)
  values ('review', p_review_id, case when p_visible then 'restore' else 'hide' end::public.moderation_action_type, v_reason, (select auth.uid()));
  perform private.log_admin_action('reviews.moderate', 'review', p_review_id::text, null, jsonb_build_object('is_visible', p_visible), v_reason);
  return jsonb_build_object('review_id', p_review_id, 'is_visible', p_visible);
end;
$$;

create or replace function public.admin_override_booking_status(p_booking_ref text, p_status public.booking_status, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := private.require_reason(p_reason);
  v_before public.bookings;
begin
  perform private.require_admin('bookings.override');
  select * into v_before from public.bookings where reference_code = p_booking_ref for update;
  if not found then perform private.fail('NOT_FOUND', 'Booking not found.'); end if;
  perform private.set_actor('admin', v_reason);
  update public.bookings set status = p_status where id = v_before.id;   -- capacity trigger still applies
  perform private.log_admin_action('bookings.override', 'booking', p_booking_ref,
    jsonb_build_object('status', v_before.status), jsonb_build_object('status', p_status), v_reason);
  return jsonb_build_object('reference_code', p_booking_ref, 'status', p_status);
end;
$$;

create or replace function public.admin_resolve_dispute(
  p_dispute_id uuid, p_status public.dispute_status, p_resolution text,
  p_booking_status public.booking_status default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolution text := private.require_reason(p_resolution);
  v_d public.disputes;
  v_b public.bookings;
begin
  perform private.require_admin('disputes.resolve');
  if p_status not in ('resolved', 'rejected', 'under_review') then
    perform private.fail('INVALID_INPUT', 'Status must be resolved, rejected or under_review.');
  end if;
  select * into v_d from public.disputes where id = p_dispute_id for update;
  if not found then perform private.fail('NOT_FOUND', 'Dispute not found.'); end if;
  select * into v_b from public.bookings where id = v_d.booking_id for update;

  update public.disputes
     set status = p_status, resolution = v_resolution,
         resolved_by = case when p_status in ('resolved', 'rejected') then (select auth.uid()) end,
         resolved_at = case when p_status in ('resolved', 'rejected') then now() end
   where id = p_dispute_id;

  perform private.set_actor('admin', v_resolution);
  if p_booking_status is not null then
    update public.bookings set status = p_booking_status where id = v_b.id;
  elsif p_status in ('resolved', 'rejected') then
    perform private.restore_status_after_dispute(v_b.id);
  end if;

  perform private.notify(v_b.renter_id, 'dispute', 'Issue update', format('Booking %s: %s', v_b.reference_code, v_resolution), 'booking', v_b.reference_code);
  perform private.notify(v_b.owner_id,  'dispute', 'Issue update', format('Booking %s: %s', v_b.reference_code, v_resolution), 'booking', v_b.reference_code);
  perform private.log_admin_action('disputes.resolve', 'dispute', p_dispute_id::text,
    jsonb_build_object('status', v_d.status), jsonb_build_object('status', p_status, 'booking_status', p_booking_status), v_resolution);
  return jsonb_build_object('dispute_id', p_dispute_id, 'status', p_status);
end;
$$;

create or replace function public.admin_issue_refund(p_booking_ref text, p_amount numeric, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := private.require_reason(p_reason);
  v_b public.bookings;
  v_refund uuid;
begin
  perform private.require_admin('payments.refund');
  select * into v_b from public.bookings where reference_code = p_booking_ref for update;
  if not found then perform private.fail('NOT_FOUND', 'Booking not found.'); end if;
  if coalesce(p_amount, 0) <= 0 then perform private.fail('INVALID_INPUT', 'Refund amount must be above zero.'); end if;
  v_refund := private.issue_refund(v_b.id, p_amount, 'admin', (select auth.uid()), 'admin:' || gen_random_uuid()::text);
  if v_refund is null then perform private.fail('NOTHING_TO_REFUND', 'No paid balance is left on this booking.'); end if;
  perform private.log_admin_action('payments.refund', 'booking', p_booking_ref, null,
    jsonb_build_object('refund_id', v_refund, 'amount', p_amount), v_reason);
  return jsonb_build_object('refund_id', v_refund);
end;
$$;

create or replace function public.admin_record_payout(
  p_owner_id uuid, p_simulated boolean default false,
  p_provider text default 'manual', p_provider_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_total   numeric;
  v_payout  uuid;
  v_account uuid;
begin
  perform private.require_admin('payouts.manage');
  select coalesce(sum(e.net), 0) into v_total
  from public.owner_earnings e
  where e.owner_id = p_owner_id and e.status = 'available' and e.payout_id is null and e.is_simulated = p_simulated;
  if v_total <= 0 then perform private.fail('NOTHING_TO_PAY', 'This owner has no available earnings of that kind.'); end if;

  select a.id into v_account from public.owner_payout_accounts a where a.owner_id = p_owner_id and a.is_default;

  insert into public.owner_payouts (owner_id, payout_account_id, amount, status, provider, provider_ref,
                                    is_simulated, scheduled_for, paid_at, created_by, period_end)
  values (p_owner_id, v_account, v_total, 'paid', p_provider, p_provider_ref,
          p_simulated, current_date, now(), (select auth.uid()), current_date)
  returning id into v_payout;

  update public.owner_earnings set status = 'paid_out', payout_id = v_payout
  where owner_id = p_owner_id and status = 'available' and payout_id is null and is_simulated = p_simulated;

  perform private.notify(p_owner_id, 'payout', 'Payout sent',
    format('A payout of PHP %s was recorded%s.', to_char(v_total, 'FM999,999,990.00'), case when p_simulated then ' (simulated)' else '' end),
    'payout', v_payout::text);
  perform private.log_admin_action('payouts.record', 'owner', p_owner_id::text, null,
    jsonb_build_object('payout_id', v_payout, 'amount', v_total, 'simulated', p_simulated), null);
  return jsonb_build_object('payout_id', v_payout, 'amount', v_total);
end;
$$;

create or replace function public.admin_update_setting(p_key text, p_value jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_before jsonb;
begin
  perform private.require_admin('settings.update');
  select value into v_before from public.platform_settings where key = p_key;
  if not found then perform private.fail('NOT_FOUND', 'Unknown setting.'); end if;

  -- Rule R1: production cannot start while demo identities exist.
  if p_key = 'environment' and p_value #>> '{}' = 'production'
     and exists (select 1 from public.profiles where is_demo) then
    perform private.fail('DEMO_DATA_PRESENT', 'Remove demo data first: select public.demo_purge();');
  end if;
  if p_key = 'environment' and p_value #>> '{}' not in ('development', 'staging', 'production') then
    perform private.fail('INVALID_INPUT', 'environment must be development, staging or production.');
  end if;
  if p_key = 'payment_mode' and p_value #>> '{}' not in ('demo', 'live') then
    perform private.fail('INVALID_INPUT', 'payment_mode must be demo or live.');
  end if;

  update public.platform_settings set value = p_value, updated_by = (select auth.uid()) where key = p_key;
  perform private.log_admin_action('settings.update', 'setting', p_key, jsonb_build_object('value', v_before), jsonb_build_object('value', p_value), null);
  return jsonb_build_object('key', p_key, 'value', p_value);
end;
$$;

create or replace function public.admin_grant_role(p_user_id uuid, p_role public.admin_role, p_require_mfa boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_admin('admins.manage');
  if not exists (select 1 from auth.users where id = p_user_id) then
    perform private.fail('NOT_FOUND', 'User not found.');
  end if;
  insert into public.platform_admins (user_id, role, is_active, require_mfa, granted_by)
  values (p_user_id, p_role, true, p_require_mfa, (select auth.uid()))
  on conflict (user_id) do update
    set role = excluded.role, is_active = true, revoked_at = null, require_mfa = excluded.require_mfa,
        granted_by = excluded.granted_by, granted_at = now(), updated_at = now();
  perform private.log_admin_action('admins.grant', 'user', p_user_id::text, null,
    jsonb_build_object('role', p_role, 'require_mfa', p_require_mfa), null);
  return jsonb_build_object('user_id', p_user_id, 'role', p_role);
end;
$$;

create or replace function public.admin_revoke_role(p_user_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := private.require_reason(p_reason);
  v_row public.platform_admins;
begin
  perform private.require_admin('admins.manage');
  select * into v_row from public.platform_admins where user_id = p_user_id for update;
  if not found then perform private.fail('NOT_FOUND', 'That user is not an admin.'); end if;
  if v_row.role = 'super_admin'
     and (select count(*) from public.platform_admins where role = 'super_admin' and is_active and revoked_at is null) <= 1 then
    perform private.fail('LAST_SUPER_ADMIN', 'You cannot revoke the last active super admin.');
  end if;
  update public.platform_admins set is_active = false, revoked_at = now() where user_id = p_user_id;
  perform private.log_admin_action('admins.revoke', 'user', p_user_id::text, jsonb_build_object('role', v_row.role), null, v_reason);
  return jsonb_build_object('user_id', p_user_id, 'revoked', true);
end;
$$;

-- Platform-wide analytics. Simulated money is reported separately (rule R1).
create or replace function public.admin_platform_metrics(
  p_from timestamptz default now() - interval '30 days', p_to timestamptz default now())
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v jsonb;
begin
  perform private.require_admin('analytics.read');
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to),
    'users', jsonb_build_object(
      'renters', (select count(*) from public.profiles where account_type = 'renter' and not is_demo),
      'owners',  (select count(*) from public.profiles where account_type = 'owner'  and not is_demo),
      'new_in_period', (select count(*) from public.profiles where created_at between p_from and p_to and not is_demo),
      'suspended', (select count(*) from public.profiles where account_status <> 'active')),
    'listings', jsonb_build_object(
      'active', (select count(*) from public.listings where status = 'active' and moderation_status = 'approved'),
      'flagged_or_removed', (select count(*) from public.listings where moderation_status <> 'approved')),
    'bookings_by_status', coalesce((
      select jsonb_object_agg(s.status, s.n) from (
        select status::text as status, count(*) as n from public.bookings
        where created_at between p_from and p_to and not is_simulated group by status) s), '{}'::jsonb),
    'gmv', (select coalesce(sum(amount), 0) from public.payment_transactions
            where status in ('succeeded', 'partially_refunded', 'refunded') and not is_simulated and paid_at between p_from and p_to),
    'refunds', (select coalesce(sum(amount), 0) from public.payment_refunds
                where status = 'succeeded' and not is_simulated and processed_at between p_from and p_to),
    'platform_revenue', (select coalesce(sum(renter_fee + owner_commission), 0) from public.bookings
                         where status = 'completed' and not is_simulated and updated_at between p_from and p_to),
    'simulated_gmv', (select coalesce(sum(amount), 0) from public.payment_transactions
                      where is_simulated and paid_at between p_from and p_to),
    'open_disputes', (select count(*) from public.disputes where status in ('open', 'under_review')),
    'pending_verifications', (select count(*) from public.verification_requests where status = 'pending'),
    'open_support_tickets', (select count(*) from public.support_tickets where status in ('open', 'pending')))
  into v;
  return v;
end;
$$;

create or replace function public.admin_list_webhook_events(p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_admin('payments.read');
  return coalesce((
    select jsonb_agg(to_jsonb(e) - 'payload' order by e.received_at desc)
    from (select * from private.payment_webhook_events order by received_at desc
          limit least(greatest(coalesce(p_limit, 50), 1), 500)) e), '[]'::jsonb);
end;
$$;

-- #############################################################################
-- 09_storage_policies.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 09 · Storage buckets and policies
-- -----------------------------------------------------------------------------
-- Path convention (enforced below):
--   avatars, listing-images, storefront-media, identity-documents:
--       <auth.uid()>/<random-uuid>.<ext>
--   booking-evidence:
--       <booking_id>/<auth.uid()>/<random-uuid>.<ext>
-- Size limits and MIME types are enforced by the bucket itself.
-- identity-documents and booking-evidence are PRIVATE: no public URLs ever.
-- =============================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('avatars',            'avatars',            true,  2097152,  array['image/jpeg', 'image/png', 'image/webp']),
  ('listing-images',     'listing-images',     true,  5242880,  array['image/jpeg', 'image/png', 'image/webp']),
  ('storefront-media',   'storefront-media',   true,  5242880,  array['image/jpeg', 'image/png', 'image/webp']),
  ('identity-documents', 'identity-documents', false, 10485760, array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']),
  ('booking-evidence',   'booking-evidence',   false, 8388608,  array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public             = excluded.public,
      file_size_limit    = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- avatars: anyone can view; a user manages only their own folder -------------
drop policy if exists "ovrino avatars read" on storage.objects;
create policy "ovrino avatars read" on storage.objects
  for select to anon, authenticated
  using (bucket_id = 'avatars');

drop policy if exists "ovrino avatars insert own" on storage.objects;
create policy "ovrino avatars insert own" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'avatars'
              and (storage.foldername(name))[1] = (select auth.uid())::text
              and (select private.is_active_user()));

drop policy if exists "ovrino avatars update own" on storage.objects;
create policy "ovrino avatars update own" on storage.objects
  for update to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid())::text)
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid())::text);

drop policy if exists "ovrino avatars delete own" on storage.objects;
create policy "ovrino avatars delete own" on storage.objects
  for delete to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid())::text);

-- listing-images and storefront-media: public view; owner accounts write own --
drop policy if exists "ovrino listing media read" on storage.objects;
create policy "ovrino listing media read" on storage.objects
  for select to anon, authenticated
  using (bucket_id in ('listing-images', 'storefront-media'));

drop policy if exists "ovrino listing media insert own" on storage.objects;
create policy "ovrino listing media insert own" on storage.objects
  for insert to authenticated
  with check (bucket_id in ('listing-images', 'storefront-media')
              and (storage.foldername(name))[1] = (select auth.uid())::text
              and (select private.is_owner()));

drop policy if exists "ovrino listing media update own" on storage.objects;
create policy "ovrino listing media update own" on storage.objects
  for update to authenticated
  using (bucket_id in ('listing-images', 'storefront-media')
         and (storage.foldername(name))[1] = (select auth.uid())::text
         and (select private.is_owner()))
  with check (bucket_id in ('listing-images', 'storefront-media')
              and (storage.foldername(name))[1] = (select auth.uid())::text);

drop policy if exists "ovrino listing media delete own" on storage.objects;
create policy "ovrino listing media delete own" on storage.objects
  for delete to authenticated
  using (bucket_id in ('listing-images', 'storefront-media')
         and (storage.foldername(name))[1] = (select auth.uid())::text);

-- identity-documents: PRIVATE. Users add files to their own folder and can
-- read them back; reviewers with verifications.review can read. No public
-- access, no overwrite or delete by users (submitted evidence is immutable).
drop policy if exists "ovrino identity docs insert own" on storage.objects;
create policy "ovrino identity docs insert own" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'identity-documents'
              and (storage.foldername(name))[1] = (select auth.uid())::text
              and (select private.is_active_user()));

drop policy if exists "ovrino identity docs read own or reviewer" on storage.objects;
create policy "ovrino identity docs read own or reviewer" on storage.objects
  for select to authenticated
  using (bucket_id = 'identity-documents'
         and ((storage.foldername(name))[1] = (select auth.uid())::text
              or (select private.has_admin_permission('verifications.review'))));

-- booking-evidence: PRIVATE. Only the two booking parties (and admins with
-- bookings.read) can read; each party uploads into its own sub-folder.
drop policy if exists "ovrino booking evidence insert party" on storage.objects;
create policy "ovrino booking evidence insert party" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'booking-evidence'
              and (storage.foldername(name))[2] = (select auth.uid())::text
              and private.is_booking_party(private.try_uuid((storage.foldername(name))[1])));

drop policy if exists "ovrino booking evidence read party" on storage.objects;
create policy "ovrino booking evidence read party" on storage.objects
  for select to authenticated
  using (bucket_id = 'booking-evidence'
         and (private.is_booking_party(private.try_uuid((storage.foldername(name))[1]))
              or (select private.has_admin_permission('bookings.read'))));

-- #############################################################################
-- 10_rls_security_policies.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 10 · Grants and Row Level Security policies
-- -----------------------------------------------------------------------------
-- Layer 1  RLS is enabled on every table (in the file that creates it).
-- Layer 2  Table privileges: Supabase's broad default grants are revoked and
--          replaced by SELECT for API roles (RLS decides which rows) plus
--          COLUMN-LEVEL write grants only where the app may write directly.
--          Protected columns (account_type, statuses, ratings, money, ownership)
--          can never be written by the app; server functions own them.
-- Layer 3  Policies below. Helper calls are wrapped as (select …) so they run
--          once per statement. Writes to bookings, payments, earnings, reviews,
--          disputes, messages and notifications happen only in file 12 functions.
-- =============================================================================

-- Layer 2: privileges ------------------------------------------------------------
do $$
declare
  t text;
begin
  foreach t in array array[
    'profiles', 'renter_profiles', 'owner_profiles', 'owner_storefronts', 'verification_requests',
    'platform_admins', 'admin_permissions', 'categories', 'booking_terms', 'listings',
    'listing_images', 'listing_availability', 'saved_listings', 'bookings', 'booking_status_history',
    'booking_inspections', 'booking_deposits', 'disputes', 'listing_reviews', 'platform_settings',
    'payment_methods', 'payment_transactions', 'payment_refunds', 'owner_payout_accounts',
    'owner_payouts', 'owner_earnings', 'conversations', 'conversation_participants', 'messages',
    'notifications', 'support_tickets', 'admin_audit_logs', 'moderation_actions']
  loop
    execute format('revoke all on table public.%I from anon, authenticated', t);
    -- Signed-in users may SELECT; RLS policies below decide which rows.
    execute format('grant select on table public.%I to authenticated', t);
    execute format('grant all on table public.%I to service_role', t);
  end loop;

  -- Visitors (not signed in) can only read the public marketplace catalog,
  -- so the app can be explored without registering. Everything else is
  -- unreachable for anon even before RLS is evaluated (least privilege).
  foreach t in array array[
    'profiles', 'owner_storefronts', 'categories', 'booking_terms', 'listings',
    'listing_images', 'listing_availability', 'listing_reviews', 'platform_settings']
  loop
    execute format('grant select on table public.%I to anon', t);
  end loop;
end
$$;

revoke all on sequence public.booking_reference_seq from anon, authenticated;
grant usage, select on sequence public.booking_reference_seq to service_role;

-- Internal tables are never reachable by API roles.
revoke all on all tables in schema private from anon, authenticated;
grant all on all tables in schema private to service_role;

-- Column-level write grants (everything not listed is read-only for the app).
grant update (display_name, avatar_url) on public.profiles to authenticated;
grant update (phone, city, delivery_address) on public.renter_profiles to authenticated;
grant update (phone, legal_name, business_type, registration_type, registration_number, business_address)
  on public.owner_profiles to authenticated;
grant update (store_name, description, logo_url, cover_url, business_type_label, service_area, is_published)
  on public.owner_storefronts to authenticated;
grant insert (owner_id, slug, name, pricing_unit, minimum_duration, deposit_policy, cancellation_policy,
              late_policy, damage_policy, handover_instructions, service_policy, free_cancellation_days,
              late_cancellation_penalty, is_active),
      update (name, pricing_unit, minimum_duration, deposit_policy, cancellation_policy, late_policy,
              damage_policy, handover_instructions, service_policy, free_cancellation_days,
              late_cancellation_penalty, is_active),
      delete
  on public.booking_terms to authenticated;
grant insert (owner_id, category_id, terms_id, type, title, description, condition, specifications,
              quantity_total, pricing_unit, base_price, deposit_amount, delivery_fee, location_label,
              delivery_methods, status),
      update (category_id, terms_id, type, title, description, condition, specifications, quantity_total,
              pricing_unit, base_price, deposit_amount, delivery_fee, location_label, delivery_methods, status),
      delete
  on public.listings to authenticated;
grant insert (listing_id, url, storage_path, sort_order, is_cover, alt_text),
      update (url, storage_path, sort_order, is_cover, alt_text),
      delete
  on public.listing_images to authenticated;
grant insert (listing_id, kind, start_date, end_date, start_at, end_at, available_quantity, notes),
      update (kind, start_date, end_date, start_at, end_at, available_quantity, notes),
      delete
  on public.listing_availability to authenticated;
grant insert (user_id, listing_id), delete on public.saved_listings to authenticated;
grant delete on public.payment_methods to authenticated;
grant update (is_read), delete on public.notifications to authenticated;
grant update (is_muted) on public.conversation_participants to authenticated;
grant insert (user_id, topic, message, booking_id) on public.support_tickets to authenticated;

-- Layer 3: policies ---------------------------------------------------------------

-- profiles: public identity card ------------------------------------------------
drop policy if exists "profiles: public read" on public.profiles;
create policy "profiles: public read" on public.profiles for select to anon, authenticated
  using (account_status <> 'banned'
         or id = (select auth.uid())
         or (select private.has_admin_permission('users.read')));

drop policy if exists "profiles: update own" on public.profiles;
create policy "profiles: update own" on public.profiles for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

-- renter_profiles / owner_profiles: private, own row only -------------------------
drop policy if exists "renter_profiles: read own" on public.renter_profiles;
create policy "renter_profiles: read own" on public.renter_profiles for select to authenticated
  using (user_id = (select auth.uid()) or (select private.has_admin_permission('users.read')));

drop policy if exists "renter_profiles: update own" on public.renter_profiles;
create policy "renter_profiles: update own" on public.renter_profiles for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

drop policy if exists "owner_profiles: read own" on public.owner_profiles;
create policy "owner_profiles: read own" on public.owner_profiles for select to authenticated
  using (user_id = (select auth.uid()) or (select private.has_admin_permission('users.read')));

drop policy if exists "owner_profiles: update own" on public.owner_profiles;
create policy "owner_profiles: update own" on public.owner_profiles for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

-- owner_storefronts: public when published -------------------------------------
drop policy if exists "owner_storefronts: public read" on public.owner_storefronts;
create policy "owner_storefronts: public read" on public.owner_storefronts for select to anon, authenticated
  using (private.owner_is_public(owner_id)
         or owner_id = (select auth.uid())
         or (select private.has_admin_permission('storefronts.moderate'))
         or (select private.has_admin_permission('users.read')));

drop policy if exists "owner_storefronts: update own" on public.owner_storefronts;
create policy "owner_storefronts: update own" on public.owner_storefronts for update to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid()));

-- verification_requests ----------------------------------------------------------
drop policy if exists "verification_requests: read own" on public.verification_requests;
create policy "verification_requests: read own" on public.verification_requests for select to authenticated
  using (user_id = (select auth.uid()) or (select private.has_admin_permission('verifications.review')));

-- platform_admins / admin_permissions ---------------------------------------------
drop policy if exists "platform_admins: read own or manager" on public.platform_admins;
create policy "platform_admins: read own or manager" on public.platform_admins for select to authenticated
  using (user_id = (select auth.uid()) or (select private.has_admin_permission('admins.manage')));

drop policy if exists "admin_permissions: admins read" on public.admin_permissions;
create policy "admin_permissions: admins read" on public.admin_permissions for select to authenticated
  using ((select private.is_platform_admin()));

-- categories --------------------------------------------------------------------
drop policy if exists "categories: public read" on public.categories;
create policy "categories: public read" on public.categories for select to anon, authenticated
  using (is_active or (select private.has_admin_permission('listings.moderate')));

-- booking_terms ------------------------------------------------------------------
drop policy if exists "booking_terms: public read" on public.booking_terms;
create policy "booking_terms: public read" on public.booking_terms for select to anon, authenticated
  using (is_active or owner_id = (select auth.uid()));

drop policy if exists "booking_terms: owners insert own" on public.booking_terms;
create policy "booking_terms: owners insert own" on public.booking_terms for insert to authenticated
  with check (owner_id = (select auth.uid()) and (select private.is_owner()));

drop policy if exists "booking_terms: owners update own" on public.booking_terms;
create policy "booking_terms: owners update own" on public.booking_terms for update to authenticated
  using (owner_id = (select auth.uid()))
  with check (owner_id = (select auth.uid()));

drop policy if exists "booking_terms: owners delete own" on public.booking_terms;
create policy "booking_terms: owners delete own" on public.booking_terms for delete to authenticated
  using (owner_id = (select auth.uid()));

-- listings -----------------------------------------------------------------------
drop policy if exists "listings: public read" on public.listings;
create policy "listings: public read" on public.listings for select to anon, authenticated
  using ((status = 'active' and moderation_status = 'approved' and private.owner_is_public(owner_id))
         or owner_id = (select auth.uid())
         or private.has_booked_listing(id)
         or (select private.has_admin_permission('listings.moderate'))
         or (select private.has_admin_permission('bookings.read')));

drop policy if exists "listings: owners insert own" on public.listings;
create policy "listings: owners insert own" on public.listings for insert to authenticated
  with check (owner_id = (select auth.uid()) and (select private.is_owner()));

drop policy if exists "listings: owners update own" on public.listings;
create policy "listings: owners update own" on public.listings for update to authenticated
  using (owner_id = (select auth.uid()) and (select private.is_owner()))
  with check (owner_id = (select auth.uid()));

drop policy if exists "listings: owners delete own drafts" on public.listings;
create policy "listings: owners delete own drafts" on public.listings for delete to authenticated
  using (owner_id = (select auth.uid()) and status = 'draft');

-- listing_images / listing_availability: follow the parent listing -----------------
drop policy if exists "listing_images: read with listing" on public.listing_images;
create policy "listing_images: read with listing" on public.listing_images for select to anon, authenticated
  using (exists (select 1 from public.listings l where l.id = listing_images.listing_id));

drop policy if exists "listing_images: owners write" on public.listing_images;
create policy "listing_images: owners write" on public.listing_images for all to authenticated
  using (exists (select 1 from public.listings l
                 where l.id = listing_images.listing_id and l.owner_id = (select auth.uid())))
  with check (exists (select 1 from public.listings l
                      where l.id = listing_images.listing_id and l.owner_id = (select auth.uid())));

drop policy if exists "listing_availability: read with listing" on public.listing_availability;
create policy "listing_availability: read with listing" on public.listing_availability for select to anon, authenticated
  using (exists (select 1 from public.listings l where l.id = listing_availability.listing_id));

drop policy if exists "listing_availability: owners write" on public.listing_availability;
create policy "listing_availability: owners write" on public.listing_availability for all to authenticated
  using (exists (select 1 from public.listings l
                 where l.id = listing_availability.listing_id and l.owner_id = (select auth.uid())))
  with check (exists (select 1 from public.listings l
                      where l.id = listing_availability.listing_id and l.owner_id = (select auth.uid())));

-- saved_listings: renters only ------------------------------------------------------
drop policy if exists "saved_listings: read own" on public.saved_listings;
create policy "saved_listings: read own" on public.saved_listings for select to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "saved_listings: renters insert own" on public.saved_listings;
create policy "saved_listings: renters insert own" on public.saved_listings for insert to authenticated
  with check (user_id = (select auth.uid()) and (select private.is_renter()));

drop policy if exists "saved_listings: delete own" on public.saved_listings;
create policy "saved_listings: delete own" on public.saved_listings for delete to authenticated
  using (user_id = (select auth.uid()));

-- bookings and their children: the two parties only -------------------------------
drop policy if exists "bookings: parties read" on public.bookings;
create policy "bookings: parties read" on public.bookings for select to authenticated
  using (renter_id = (select auth.uid())
         or owner_id = (select auth.uid())
         or (select private.has_admin_permission('bookings.read')));

drop policy if exists "booking_status_history: parties read" on public.booking_status_history;
create policy "booking_status_history: parties read" on public.booking_status_history for select to authenticated
  using (private.is_booking_party(booking_id) or (select private.has_admin_permission('bookings.read')));

drop policy if exists "booking_inspections: parties read" on public.booking_inspections;
create policy "booking_inspections: parties read" on public.booking_inspections for select to authenticated
  using (private.is_booking_party(booking_id) or (select private.has_admin_permission('bookings.read')));

drop policy if exists "booking_deposits: parties read" on public.booking_deposits;
create policy "booking_deposits: parties read" on public.booking_deposits for select to authenticated
  using (private.is_booking_party(booking_id) or (select private.has_admin_permission('bookings.read')));

drop policy if exists "disputes: parties read" on public.disputes;
create policy "disputes: parties read" on public.disputes for select to authenticated
  using (private.is_booking_party(booking_id)
         or (select private.has_admin_permission('disputes.resolve'))
         or (select private.has_admin_permission('bookings.read')));

-- listing_reviews: public when visible -----------------------------------------------
drop policy if exists "listing_reviews: public read" on public.listing_reviews;
create policy "listing_reviews: public read" on public.listing_reviews for select to anon, authenticated
  using (is_visible
         or author_id = (select auth.uid())
         or owner_id = (select auth.uid())
         or (select private.has_admin_permission('reviews.moderate')));

-- platform_settings: public rows only ----------------------------------------------
drop policy if exists "platform_settings: public read" on public.platform_settings;
create policy "platform_settings: public read" on public.platform_settings for select to anon, authenticated
  using (is_public
         or (select private.has_admin_permission('settings.update'))
         or (select private.has_admin_permission('analytics.read')));

-- payments and finance ---------------------------------------------------------------
drop policy if exists "payment_methods: read own" on public.payment_methods;
create policy "payment_methods: read own" on public.payment_methods for select to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "payment_methods: delete own" on public.payment_methods;
create policy "payment_methods: delete own" on public.payment_methods for delete to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "payment_transactions: parties read" on public.payment_transactions;
create policy "payment_transactions: parties read" on public.payment_transactions for select to authenticated
  using (payer_id = (select auth.uid())
         or owner_id = (select auth.uid())
         or (select private.has_admin_permission('payments.read')));

drop policy if exists "payment_refunds: parties read" on public.payment_refunds;
create policy "payment_refunds: parties read" on public.payment_refunds for select to authenticated
  using (private.is_booking_party(booking_id) or (select private.has_admin_permission('payments.read')));

drop policy if exists "owner_payout_accounts: read own" on public.owner_payout_accounts;
create policy "owner_payout_accounts: read own" on public.owner_payout_accounts for select to authenticated
  using (owner_id = (select auth.uid()) or (select private.has_admin_permission('payouts.manage')));

drop policy if exists "owner_payouts: read own" on public.owner_payouts;
create policy "owner_payouts: read own" on public.owner_payouts for select to authenticated
  using (owner_id = (select auth.uid()) or (select private.has_admin_permission('payouts.manage')));

drop policy if exists "owner_earnings: read own" on public.owner_earnings;
create policy "owner_earnings: read own" on public.owner_earnings for select to authenticated
  using (owner_id = (select auth.uid())
         or (select private.has_admin_permission('payments.read'))
         or (select private.has_admin_permission('payouts.manage')));

-- conversations and messages: participants only --------------------------------------
drop policy if exists "conversations: participants read" on public.conversations;
create policy "conversations: participants read" on public.conversations for select to authenticated
  using (renter_id = (select auth.uid())
         or owner_id = (select auth.uid())
         or (select private.has_admin_permission('support.read_messages')));

drop policy if exists "conversation_participants: participants read" on public.conversation_participants;
create policy "conversation_participants: participants read" on public.conversation_participants for select to authenticated
  using (private.is_conversation_participant(conversation_id)
         or (select private.has_admin_permission('support.read_messages')));

drop policy if exists "conversation_participants: update own" on public.conversation_participants;
create policy "conversation_participants: update own" on public.conversation_participants for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

drop policy if exists "messages: participants read" on public.messages;
create policy "messages: participants read" on public.messages for select to authenticated
  using (private.is_conversation_participant(conversation_id)
         or (select private.has_admin_permission('support.read_messages')));

-- notifications: own inbox ------------------------------------------------------------
drop policy if exists "notifications: read own" on public.notifications;
create policy "notifications: read own" on public.notifications for select to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "notifications: update own" on public.notifications;
create policy "notifications: update own" on public.notifications for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

drop policy if exists "notifications: delete own" on public.notifications;
create policy "notifications: delete own" on public.notifications for delete to authenticated
  using (user_id = (select auth.uid()));

-- support_tickets ------------------------------------------------------------------------
drop policy if exists "support_tickets: read own" on public.support_tickets;
create policy "support_tickets: read own" on public.support_tickets for select to authenticated
  using (user_id = (select auth.uid()) or (select private.has_admin_permission('support.manage')));

drop policy if exists "support_tickets: create own" on public.support_tickets;
create policy "support_tickets: create own" on public.support_tickets for insert to authenticated
  with check (user_id = (select auth.uid()) and (select private.is_active_user()));

-- admin tables ---------------------------------------------------------------------------
drop policy if exists "admin_audit_logs: auditors read" on public.admin_audit_logs;
create policy "admin_audit_logs: auditors read" on public.admin_audit_logs for select to authenticated
  using ((select private.has_admin_permission('audit.read')));

drop policy if exists "moderation_actions: moderators read" on public.moderation_actions;
create policy "moderation_actions: moderators read" on public.moderation_actions for select to authenticated
  using ((select private.has_admin_permission('users.suspend'))
         or (select private.has_admin_permission('listings.moderate'))
         or (select private.has_admin_permission('audit.read')));

-- #############################################################################
-- 11_indexes_and_performance.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 11 · Indexes, views and read APIs
-- -----------------------------------------------------------------------------
-- Cache-ready read path:
--   * listing_cards view      one row per listing card (cover, store, category)
--   * search_listings()       filtered, sorted, paginated search (max 50/page)
--   * get_listing_availability() / check_listing_availability()
--                             FRESH per-day stock. Never cache these results.
--   * owner_dashboard_stats() server-side aggregates for the owner dashboard
-- =============================================================================

-- Foreign-key and lookup indexes ---------------------------------------------------
create index if not exists categories_parent_idx            on public.categories (parent_id);
create index if not exists booking_terms_owner_idx          on public.booking_terms (owner_id);
create index if not exists listings_status_category_idx     on public.listings (status, moderation_status, category_id);
create index if not exists listings_owner_status_idx        on public.listings (owner_id, status);
create index if not exists listings_terms_idx               on public.listings (terms_id);
create index if not exists listings_price_idx               on public.listings (base_price);
create index if not exists listings_rating_idx              on public.listings (rating_average desc);
create index if not exists listings_published_idx           on public.listings (published_at desc);
create index if not exists listings_search_idx              on public.listings using gin (search_vector);
create index if not exists listings_title_trgm_idx          on public.listings using gin (title extensions.gin_trgm_ops);
create index if not exists listing_images_listing_idx       on public.listing_images (listing_id, sort_order);
create index if not exists listing_availability_range_idx   on public.listing_availability (listing_id, start_date, end_date);
create index if not exists saved_listings_listing_idx       on public.saved_listings (listing_id);

create index if not exists bookings_listing_range_gist      on public.bookings
  using gist (listing_id, daterange(start_date, end_date, '[]'));
create index if not exists bookings_listing_status_idx      on public.bookings (listing_id, status);
create index if not exists bookings_renter_created_idx      on public.bookings (renter_id, created_at desc);
create index if not exists bookings_owner_status_idx        on public.bookings (owner_id, status, created_at desc);
create index if not exists bookings_active_holds_idx        on public.bookings (hold_expires_at) where status = 'pendingPayment';
create index if not exists bookings_terms_idx               on public.bookings (terms_id);
create index if not exists booking_status_history_idx       on public.booking_status_history (booking_id, created_at);
create index if not exists booking_inspections_booking_idx  on public.booking_inspections (booking_id);
create index if not exists disputes_booking_idx             on public.disputes (booking_id);
create index if not exists disputes_status_idx              on public.disputes (status, created_at desc);
create index if not exists disputes_reporter_idx            on public.disputes (reporter_id);
create index if not exists listing_reviews_listing_idx      on public.listing_reviews (listing_id, created_at desc) where is_visible;
create index if not exists listing_reviews_owner_idx        on public.listing_reviews (owner_id);
create index if not exists listing_reviews_author_idx       on public.listing_reviews (author_id);
create index if not exists verification_requests_user_idx   on public.verification_requests (user_id, submitted_at desc);
create index if not exists verification_requests_status_idx on public.verification_requests (status, submitted_at);

create index if not exists payment_methods_user_idx         on public.payment_methods (user_id);
create index if not exists payment_tx_booking_idx           on public.payment_transactions (booking_id);
create index if not exists payment_tx_payer_idx             on public.payment_transactions (payer_id, created_at desc);
create index if not exists payment_tx_owner_idx             on public.payment_transactions (owner_id);
create index if not exists payment_tx_status_idx            on public.payment_transactions (status, created_at);
create index if not exists payment_refunds_tx_idx           on public.payment_refunds (transaction_id);
create index if not exists payment_refunds_booking_idx      on public.payment_refunds (booking_id);
create index if not exists payment_refunds_pending_idx      on public.payment_refunds (status) where status in ('pending', 'processing');
create index if not exists owner_earnings_owner_idx         on public.owner_earnings (owner_id, status, available_at);
create index if not exists owner_earnings_payout_idx        on public.owner_earnings (payout_id);
create index if not exists owner_payouts_owner_idx          on public.owner_payouts (owner_id, created_at desc);
create index if not exists owner_payout_accounts_owner_idx  on public.owner_payout_accounts (owner_id);

create index if not exists conversations_renter_idx         on public.conversations (renter_id, last_message_at desc);
create index if not exists conversations_owner_idx          on public.conversations (owner_id, last_message_at desc);
create index if not exists conversations_listing_idx        on public.conversations (listing_id);
create index if not exists conversations_booking_idx        on public.conversations (booking_id);
create index if not exists conversation_participants_user_idx on public.conversation_participants (user_id);
create index if not exists messages_conversation_idx        on public.messages (conversation_id, created_at desc);
create index if not exists messages_sender_idx              on public.messages (sender_id);
create index if not exists notifications_user_idx           on public.notifications (user_id, is_read, created_at desc);
create index if not exists support_tickets_user_idx         on public.support_tickets (user_id, created_at desc);
create index if not exists support_tickets_status_idx       on public.support_tickets (status, created_at);
create index if not exists admin_audit_logs_created_idx     on public.admin_audit_logs (created_at desc);
create index if not exists admin_audit_logs_target_idx      on public.admin_audit_logs (target_type, target_id);
create index if not exists moderation_actions_target_idx    on public.moderation_actions (target_type, target_id, created_at desc);

-- -----------------------------------------------------------------------------
-- listing_cards: one row per card. security_invoker = RLS of the caller applies.
-- -----------------------------------------------------------------------------
create or replace view public.listing_cards
with (security_invoker = true)
as
select
  l.id,
  l.owner_id,
  l.type,
  l.category_id,
  c.slug  as category_slug,
  pc.slug as parent_category_slug,
  l.title,
  l.description,
  l.base_price,
  l.pricing_unit,
  l.deposit_amount,
  l.quantity_total,
  l.location_label,
  l.delivery_methods,
  l.rating_average,
  l.review_count,
  l.status,
  l.moderation_status,
  coalesce(
    (select i.url from public.listing_images i
     where i.listing_id = l.id
     order by i.is_cover desc, i.sort_order, i.created_at
     limit 1), '') as cover_url,
  s.store_name,
  l.search_vector,
  l.published_at,
  l.created_at
from public.listings l
join public.categories c on c.id = l.category_id
left join public.categories pc on pc.id = c.parent_id
join public.owner_storefronts s on s.owner_id = l.owner_id;

-- Supabase's default privileges grant ALL on new views; keep this one read-only.
revoke all on public.listing_cards from anon, authenticated;
grant select on public.listing_cards to anon, authenticated, service_role;
comment on view public.listing_cards is 'Listing cards for Discover, Search and Storefront. Cache for a few minutes at most.';

-- -----------------------------------------------------------------------------
-- search_listings: mirrors the app's filterListings() plus pagination.
--   p_category: a category slug, 'services' (= every service), or null/'all'
--   p_sort:     'relevance' (default) | 'priceLow' | 'priceHigh' | 'rating' | 'newest'
-- -----------------------------------------------------------------------------
create or replace function public.search_listings(
  p_query     text default null,
  p_category  text default null,
  p_type      public.listing_type default null,
  p_price_max numeric default null,
  p_sort      text default 'relevance',
  p_limit     integer default 20,
  p_offset    integer default 0)
returns setof public.listing_cards
language sql
stable
security invoker
set search_path = ''
as $$
  with q as (
    select nullif(btrim(coalesce(p_query, '')), '') as text,
           case when nullif(btrim(coalesce(p_query, '')), '') is null then null
                else websearch_to_tsquery('simple'::regconfig, btrim(p_query)) end as ts
  )
  select c.*
  from public.listing_cards c, q
  where c.status = 'active'
    and c.moderation_status = 'approved'
    and (p_category is null or p_category in ('', 'all')
         or (p_category = 'services' and c.type = 'service')
         or c.category_slug = p_category
         or c.parent_category_slug = p_category)
    and (p_type is null or c.type = p_type)
    and (p_price_max is null or p_price_max <= 0 or c.base_price <= p_price_max)
    and (q.text is null
         or c.search_vector @@ q.ts
         or strpos(lower(c.title), lower(q.text)) > 0
         or strpos(lower(c.location_label), lower(q.text)) > 0)
  order by
    case when p_sort = 'priceLow'  then c.base_price end asc nulls last,
    case when p_sort = 'priceHigh' then c.base_price end desc nulls last,
    case when p_sort = 'rating'    then c.rating_average end desc nulls last,
    case when p_sort = 'newest'    then c.published_at end desc nulls last,
    case when q.text is not null   then ts_rank(c.search_vector, q.ts) end desc nulls last,
    c.published_at desc nulls last,
    c.id
  limit least(greatest(coalesce(p_limit, 20), 1), 50)
  offset greatest(coalesce(p_offset, 0), 0)
$$;

-- -----------------------------------------------------------------------------
-- Per-day availability. SECURITY DEFINER so it can count other renters'
-- bookings, but it only returns numbers, never who booked.
-- -----------------------------------------------------------------------------
create or replace function public.get_listing_availability(p_listing_id uuid, p_from date, p_to date)
returns table (day date, capacity integer, reserved integer, available integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_listing public.listings;
begin
  select * into v_listing from public.listings where id = p_listing_id;
  if not found
     or not ((v_listing.status = 'active' and v_listing.moderation_status = 'approved' and private.owner_is_public(v_listing.owner_id))
             or v_listing.owner_id = (select auth.uid())) then
    perform private.fail('LISTING_UNAVAILABLE', 'This listing is not available.');
  end if;
  if p_to < p_from or p_to - p_from > 180 then
    perform private.fail('INVALID_DATES', 'Ask for at most 180 days at a time.');
  end if;

  return query
  select d.day::date,
         cap.capacity,
         coalesce(r.reserved, 0)::integer,
         greatest(cap.capacity - coalesce(r.reserved, 0), 0)::integer
  from generate_series(p_from, p_to, interval '1 day') as d(day)
  cross join lateral (
    select least(case when v_listing.type = 'service' then 1 else v_listing.quantity_total end,
                 coalesce(min(a.available_quantity),
                          case when v_listing.type = 'service' then 1 else v_listing.quantity_total end))::integer as capacity
    from public.listing_availability a
    where a.listing_id = p_listing_id and a.kind = 'blocked'
      and a.start_date <= d.day::date and a.end_date >= d.day::date
  ) cap
  left join lateral (
    select sum(b.quantity)::integer as reserved
    from public.bookings b
    where b.listing_id = p_listing_id
      and b.start_date <= d.day::date and b.end_date >= d.day::date
      and private.booking_holds_stock(b.status, b.hold_expires_at)
  ) r on true
  order by 1;
end;
$$;

-- The app's hasStock / remainingStock, computed on the server.
create or replace function public.check_listing_availability(
  p_listing_id uuid, p_start_at timestamptz, p_end_at timestamptz, p_quantity integer default 1)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz    text := private.setting_text('timezone', 'Asia/Manila');
  v_type  public.listing_type;
  v_start date := (p_start_at at time zone v_tz)::date;
  v_end   date := (coalesce(p_end_at, p_start_at) at time zone v_tz)::date;
  v_min   integer;
begin
  select type into v_type from public.listings where id = p_listing_id;
  if v_type = 'service' then
    v_end := v_start;
  end if;
  select min(a.available) into v_min from public.get_listing_availability(p_listing_id, v_start, greatest(v_end, v_start)) a;
  return jsonb_build_object(
    'available', coalesce(v_min, 0) >= greatest(coalesce(p_quantity, 1), 1),
    'remaining', coalesce(v_min, 0),
    'start_date', v_start,
    'end_date', greatest(v_end, v_start));
end;
$$;

-- -----------------------------------------------------------------------------
-- Owner dashboard aggregates (the caller's own data only).
-- -----------------------------------------------------------------------------
create or replace function public.owner_dashboard_stats(
  p_from timestamptz default now() - interval '30 days', p_to timestamptz default now())
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v jsonb;
begin
  if not private.is_owner() then
    perform private.fail('OWNER_ONLY', 'Only owner accounts have a dashboard.');
  end if;
  select jsonb_build_object(
    'period', jsonb_build_object('from', p_from, 'to', p_to),
    'requests_waiting', (select count(*) from public.bookings where owner_id = v_uid and status = 'requested'),
    'running', (select count(*) from public.bookings where owner_id = v_uid
                and status in ('accepted', 'awaitingHandover', 'active', 'returnPending', 'inspectionPending',
                               'scheduled', 'inProgress', 'completionPending')),
    'completed_in_period', (select count(*) from public.bookings where owner_id = v_uid and status = 'completed'
                            and updated_at between p_from and p_to),
    'earned_in_period', (select coalesce(sum(net), 0) from public.owner_earnings where owner_id = v_uid
                         and created_at between p_from and p_to and status <> 'reversed'),
    'pending_earnings', (select coalesce(sum(net), 0) from public.owner_earnings where owner_id = v_uid and status = 'pending'),
    'available_earnings', (select coalesce(sum(net), 0) from public.owner_earnings where owner_id = v_uid and status = 'available'),
    'deposits_held', (select coalesce(sum(d.amount), 0) from public.booking_deposits d
                      join public.bookings b on b.id = d.booking_id
                      where b.owner_id = v_uid and d.status = 'held'),
    'active_listings', (select count(*) from public.listings where owner_id = v_uid and status = 'active'),
    'rating_average', (select rating_average from public.owner_storefronts where owner_id = v_uid),
    'review_count', (select review_count from public.owner_storefronts where owner_id = v_uid),
    'top_listings', coalesce((
      select jsonb_agg(t order by t.revenue desc)
      from (select l.id, l.title, coalesce(sum(b.subtotal), 0) as revenue, count(b.id) as bookings
            from public.listings l
            left join public.bookings b on b.listing_id = l.id and b.status = 'completed'
                                       and b.updated_at between p_from and p_to
            where l.owner_id = v_uid
            group by l.id, l.title
            order by revenue desc
            limit 5) t), '[]'::jsonb))
  into v;
  return v;
end;
$$;

-- #############################################################################
-- 12_triggers_and_functions.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 12 · Triggers and server functions
-- -----------------------------------------------------------------------------
-- Sections
--   A. Integrity triggers (timestamps, account types, protected columns)
--   B. Booking engine (atomic capacity, history, side effects)  ← rule R4
--   C. Money helpers (pricing, refunds, deposits, earnings)
--   D. App RPCs (called by the FlutterFlow data gateway)
--   E. Service-role RPCs (called only by Edge Functions)
--   F. Maintenance (hold expiry, earnings release, go-live check)
--   G. Function privileges (who may call what)
-- Business errors are raised as 'OVRINO_<CODE>' (see private.fail in file 01).
-- =============================================================================

-- =============================================================================
-- A. Integrity triggers
-- =============================================================================

create or replace function private.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

do $$
declare
  t text;
begin
  foreach t in array array[
    'profiles', 'renter_profiles', 'owner_profiles', 'owner_storefronts', 'verification_requests',
    'platform_admins', 'categories', 'booking_terms', 'listings', 'listing_availability', 'bookings',
    'booking_deposits', 'disputes', 'listing_reviews', 'platform_settings', 'payment_methods',
    'payment_transactions', 'payment_refunds', 'owner_payout_accounts', 'owner_payouts',
    'owner_earnings', 'conversations', 'support_tickets']
  loop
    execute format(
      'create or replace trigger set_updated_at before update on public.%I '
      'for each row execute function private.set_updated_at()', t);
  end loop;
end
$$;

-- Renter rows only for renter accounts, owner rows only for owner accounts (R2).
create or replace function private.enforce_account_type()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := (to_jsonb(new) ->> tg_argv[1])::uuid;
begin
  if not exists (select 1 from public.profiles p
                 where p.id = v_id and p.account_type = tg_argv[0]::public.account_type) then
    perform private.fail('ACCOUNT_TYPE_MISMATCH', format('This record belongs to %s accounts only.', tg_argv[0]));
  end if;
  return new;
end;
$$;

create or replace trigger enforce_renter_type before insert or update of user_id on public.renter_profiles
  for each row execute function private.enforce_account_type('renter', 'user_id');
create or replace trigger enforce_owner_type before insert or update of user_id on public.owner_profiles
  for each row execute function private.enforce_account_type('owner', 'user_id');

-- account_type is permanent; trust fields belong to the server.
create or replace function private.protect_profile()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id <> old.id or new.account_type is distinct from old.account_type then
    perform private.fail('IMMUTABLE', 'The account type of a login can never change. Create a separate account instead.');
  end if;
  if not private.is_privileged_context()
     and (new.verification_status is distinct from old.verification_status
          or new.account_status is distinct from old.account_status
          or new.is_demo is distinct from old.is_demo
          or new.created_at is distinct from old.created_at) then
    perform private.fail('NOT_ALLOWED', 'These profile fields are managed by Ovrino.');
  end if;
  return new;
end;
$$;

create or replace trigger protect_profile before update on public.profiles
  for each row execute function private.protect_profile();

-- A changed phone number needs verifying again.
create or replace function private.reset_phone_verification()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.phone is distinct from old.phone and not private.is_privileged_context() then
    new.phone_verified_at := null;
  end if;
  return new;
end;
$$;

create or replace trigger reset_phone_verification before update of phone on public.renter_profiles
  for each row execute function private.reset_phone_verification();
create or replace trigger reset_phone_verification before update of phone on public.owner_profiles
  for each row execute function private.reset_phone_verification();

-- Rule R3: secrets never belong in platform_settings.
create or replace function private.platform_settings_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.value::text ~* '(sk_(live|test)_|pk_(live|test)_|whsec_|xnd_(production|development)_|sb_secret_|service_role|eyjhbgcio|-----begin)' then
    perform private.fail('SECRET_REJECTED', 'Secrets never belong in platform_settings. Store them as Edge Function secrets.');
  end if;
  return new;
end;
$$;

create or replace trigger platform_settings_guard before insert or update on public.platform_settings
  for each row execute function private.platform_settings_guard();

-- What is still missing before a listing can be published (mirrors listingProblems()).
create or replace function private.listing_problems(p_listing public.listings)
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v text[] := '{}';
begin
  if p_listing.category_id is null then v := v || 'a category'::text; end if;
  if char_length(btrim(p_listing.title)) < 3 then v := v || 'a title'::text; end if;
  if char_length(btrim(p_listing.description)) < 10 then v := v || 'a description of at least 10 characters'::text; end if;
  if not exists (select 1 from public.listing_images i where i.listing_id = p_listing.id) then v := v || 'a cover photo'::text; end if;
  if p_listing.base_price <= 0 then v := v || 'a price above zero'::text; end if;
  if p_listing.type <> 'service' and p_listing.quantity_total < 1 then v := v || 'a quantity of at least 1'::text; end if;
  if p_listing.type <> 'service' and cardinality(p_listing.delivery_methods) = 0 then v := v || 'a handover option'::text; end if;
  if btrim(p_listing.location_label) = '' then
    v := v || (case when p_listing.type = 'service' then 'a service area' else 'a location' end)::text;
  end if;
  return v;
end;
$$;

create or replace function private.owner_verified(p_owner_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.profiles p where p.id = p_owner_id and p.verification_status = 'approved')
$$;

-- Publish gate for listings, plus protection of server-managed columns.
create or replace function private.assert_publishable(p_listing public.listings)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_problems text[];
begin
  if p_listing.moderation_status <> 'approved' then
    perform private.fail('MODERATED', 'This listing is under moderation and cannot be published.');
  end if;
  if private.setting_bool('require_verified_owner', true) and not private.owner_verified(p_listing.owner_id) then
    perform private.fail('VERIFICATION_REQUIRED', 'Publishing unlocks once your verification is approved. Your listing stays saved as a draft.');
  end if;
  v_problems := private.listing_problems(p_listing);
  if cardinality(v_problems) > 0 then
    perform private.fail('LISTING_INCOMPLETE', 'Still needed: ' || array_to_string(v_problems, ', ') || '.');
  end if;
end;
$$;

create or replace function private.listings_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_priv boolean := private.is_privileged_context();
begin
  if new.type = 'service' then
    new.quantity_total := 1;
    if cardinality(new.delivery_methods) = 0 then
      new.delivery_methods := array['At your venue'];
    end if;
  end if;

  if tg_op = 'UPDATE' then
    if new.owner_id <> old.owner_id then
      perform private.fail('IMMUTABLE', 'A listing cannot move to another owner.');
    end if;
    if new.type <> old.type and old.status <> 'draft' then
      perform private.fail('IMMUTABLE', 'Change the listing type only while it is a draft.');
    end if;
    if not v_priv and (new.rating_average <> old.rating_average or new.review_count <> old.review_count
                       or new.moderation_status <> old.moderation_status
                       or new.published_at is distinct from old.published_at) then
      perform private.fail('NOT_ALLOWED', 'Ratings and moderation are managed by Ovrino.');
    end if;
  elsif not v_priv then
    new.rating_average := 0;
    new.review_count := 0;
    new.moderation_status := 'approved';
    new.published_at := null;
  end if;

  if new.status = 'active' and (tg_op = 'INSERT' or old.status is distinct from 'active') then
    if not v_priv then
      perform private.assert_publishable(new);
    end if;
    if new.published_at is null then
      new.published_at := now();
    end if;
  end if;
  return new;
end;
$$;

create or replace trigger listings_guard before insert or update on public.listings
  for each row execute function private.listings_guard();

-- Owner blocks may not cut capacity below bookings that already hold stock.
create or replace function private.first_overbooked_day(
  p_listing_id uuid, p_start date, p_end date, p_available integer, p_exclude_block uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select d.day::date
  from generate_series(p_start, p_end, interval '1 day') as d(day)
  where (select coalesce(sum(b.quantity), 0)
         from public.bookings b
         where b.listing_id = p_listing_id
           and b.start_date <= d.day::date and b.end_date >= d.day::date
           and private.booking_holds_stock(b.status, b.hold_expires_at)) > p_available
  order by 1
  limit 1
$$;

create or replace function private.availability_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_day date;
begin
  if new.created_by is null then
    new.created_by := (select auth.uid());
  end if;
  if new.kind = 'blocked' then
    v_day := private.first_overbooked_day(new.listing_id, new.start_date, new.end_date, new.available_quantity, new.id);
    if v_day is not null then
      perform private.fail('BLOCK_CONFLICTS_BOOKINGS',
        format('Bookings already hold stock on %s. Choose other dates or decline those bookings first.', to_char(v_day, 'Mon DD')));
    end if;
  end if;
  return new;
end;
$$;

create or replace trigger availability_guard before insert or update on public.listing_availability
  for each row execute function private.availability_guard();

-- Payments: ownership and amounts are immutable; no simulated rows in live mode.
create or replace function private.payment_tx_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' and new.provider = 'demo' and private.payment_mode() = 'live' then
    perform private.fail('DEMO_PROVIDER_IN_LIVE', 'Simulated payments are disabled because payment_mode is live.');
  end if;
  if tg_op = 'UPDATE'
     and (new.booking_id, new.payer_id, new.owner_id, new.amount, new.currency, new.provider, new.is_simulated, new.idempotency_key)
         is distinct from
         (old.booking_id, old.payer_id, old.owner_id, old.amount, old.currency, old.provider, old.is_simulated, old.idempotency_key) then
    perform private.fail('IMMUTABLE', 'Payment ownership and amounts cannot change.');
  end if;
  return new;
end;
$$;

create or replace trigger payment_tx_guard before insert or update on public.payment_transactions
  for each row execute function private.payment_tx_guard();

-- =============================================================================
-- B. Booking engine
-- =============================================================================

-- Rule R4: one transaction at a time per listing; per-day capacity check.
create or replace function private.bookings_enforce_capacity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_type     public.listing_type;
  v_total    integer;
  v_capacity integer;
  v_cap_day  integer;
  v_used     integer;
  v_day      date;
begin
  if not private.booking_holds_stock(new.status, new.hold_expires_at) then
    return new;
  end if;
  if tg_op = 'UPDATE'
     and private.booking_holds_stock(old.status, old.hold_expires_at)
     and new.listing_id = old.listing_id
     and new.start_date = old.start_date and new.end_date = old.end_date
     and new.quantity <= old.quantity then
    return new;  -- footprint unchanged and already validated
  end if;

  -- Serializes every reservation of this listing until the transaction ends.
  select l.type, l.quantity_total into v_type, v_total
  from public.listings l where l.id = new.listing_id
  for update;
  v_capacity := case when v_type = 'service' then 1 else v_total end;

  for v_day in select g::date from generate_series(new.start_date, new.end_date, interval '1 day') as g loop
    select coalesce(min(a.available_quantity), v_capacity) into v_cap_day
    from public.listing_availability a
    where a.listing_id = new.listing_id and a.kind = 'blocked'
      and a.start_date <= v_day and a.end_date >= v_day;
    v_cap_day := least(v_cap_day, v_capacity);

    select coalesce(sum(b.quantity), 0) into v_used
    from public.bookings b
    where b.listing_id = new.listing_id
      and b.id <> new.id
      and b.start_date <= v_day and b.end_date >= v_day
      and private.booking_holds_stock(b.status, b.hold_expires_at);

    if v_used + new.quantity > v_cap_day then
      perform private.fail('NOT_AVAILABLE',
        format('Those dates were just taken (%s). Choose other dates or a smaller quantity.', to_char(v_day, 'Mon DD')));
    end if;
  end loop;
  return new;
end;
$$;

create or replace trigger bookings_enforce_capacity
  before insert or update of status, start_date, end_date, quantity, listing_id, hold_expires_at on public.bookings
  for each row execute function private.bookings_enforce_capacity();

-- Parties, dates and price of a booking never change after creation.
create or replace function private.bookings_protect()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (new.reference_code, new.listing_id, new.renter_id, new.owner_id, new.listing_type, new.start_at, new.end_at,
      new.start_date, new.end_date, new.quantity, new.unit_price, new.units, new.subtotal, new.renter_fee,
      new.owner_commission, new.delivery_fee, new.deposit, new.discount, new.total_due, new.currency,
      new.is_simulated, new.created_at)
     is distinct from
     (old.reference_code, old.listing_id, old.renter_id, old.owner_id, old.listing_type, old.start_at, old.end_at,
      old.start_date, old.end_date, old.quantity, old.unit_price, old.units, old.subtotal, old.renter_fee,
      old.owner_commission, old.delivery_fee, old.deposit, old.discount, old.total_due, old.currency,
      old.is_simulated, old.created_at) then
    perform private.fail('IMMUTABLE', 'The parties, dates and price of a booking cannot change. Cancel and book again.');
  end if;
  return new;
end;
$$;

create or replace trigger bookings_protect before update on public.bookings
  for each row execute function private.bookings_protect();

create or replace function private.bookings_log_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' or new.status is distinct from old.status then
    insert into public.booking_status_history (booking_id, from_status, to_status, actor_id, actor_role, reason)
    values (new.id,
            case when tg_op = 'UPDATE' then old.status end,
            new.status,
            coalesce(private.try_uuid(nullif(current_setting('ovrino.actor_id', true), '')), (select auth.uid())),
            coalesce(nullif(current_setting('ovrino.actor_role', true), '')::public.actor_role, 'system'),
            left(nullif(current_setting('ovrino.reason', true), ''), 500));
  end if;
  return null;
end;
$$;

create or replace trigger bookings_log_status after insert or update of status on public.bookings
  for each row execute function private.bookings_log_status();

-- Same labels as the app's getStatusLabel().
create or replace function private.status_label(p_status public.booking_status)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_status
    when 'pendingPayment' then 'Awaiting payment'
    when 'requested' then 'Requested'
    when 'accepted' then 'Accepted'
    when 'declined' then 'Declined'
    when 'canceled' then 'Canceled'
    when 'expired' then 'Expired'
    when 'awaitingHandover' then 'Awaiting handover'
    when 'active' then 'Active'
    when 'returnPending' then 'Return pending'
    when 'inspectionPending' then 'Inspection pending'
    when 'completed' then 'Completed'
    when 'disputed' then 'Disputed'
    when 'scheduled' then 'Scheduled'
    when 'inProgress' then 'In progress'
    when 'completionPending' then 'Completion pending'
  end
$$;

create or replace function private.notify(
  p_user uuid, p_type text, p_title text, p_body text, p_target_type text, p_target_id text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_user is null or private.is_seeding() then
    return;
  end if;
  insert into public.notifications (user_id, type, title, body, target_type, target_id)
  values (p_user, p_type, left(p_title, 120), left(coalesce(p_body, ''), 500), p_target_type, p_target_id);
end;
$$;

-- Notifications and money side effects of every status change.
create or replace function private.bookings_after_status_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_title  text;
  v_store  text;
  v_renter text;
  v_actor  text := coalesce(nullif(current_setting('ovrino.actor_role', true), ''), 'system');
  v_ref    text := new.reference_code;
begin
  if new.status = old.status then
    return null;
  end if;

  if old.status = 'pendingPayment' and new.status = 'requested' then
    perform private.ensure_booking_deposit(new.id);
  end if;
  if new.status = 'completed' then
    perform private.create_booking_earnings(new.id);
  end if;

  if private.is_seeding() then
    return null;
  end if;

  select l.title into v_title from public.listings l where l.id = new.listing_id;
  select s.store_name into v_store from public.owner_storefronts s where s.owner_id = new.owner_id;
  select p.display_name into v_renter from public.profiles p where p.id = new.renter_id;

  case new.status
    when 'requested' then
      perform private.notify(new.owner_id, 'booking_request', 'New booking request',
        format('%s requested %s.', v_renter, v_title), 'booking', v_ref);
    when 'accepted' then
      perform private.notify(new.renter_id, 'booking_update', 'Booking accepted',
        format('%s accepted your %s booking.', v_store, v_title), 'booking', v_ref);
    when 'declined' then
      perform private.notify(new.renter_id, 'booking_update', 'Booking declined',
        format('%s declined your %s request. Your payment is refunded in full.', v_store, v_title), 'booking', v_ref);
    when 'canceled' then
      if v_actor = 'renter' then
        perform private.notify(new.owner_id, 'booking_update', 'Booking canceled',
          format('%s canceled %s (%s). The dates are open again.', v_renter, v_title, v_ref), 'booking', v_ref);
      else
        perform private.notify(new.renter_id, 'booking_update', 'Booking canceled',
          format('Your %s booking (%s) was canceled.', v_title, v_ref), 'booking', v_ref);
      end if;
    when 'expired' then
      perform private.notify(new.renter_id, 'booking_update', 'Checkout expired',
        format('Your hold on %s expired before the payment finished.', v_title), 'booking', v_ref);
    when 'active' then
      perform private.notify(new.renter_id, 'booking_update', 'Rental is active',
        format('Your %s rental has started. Return it by the due date.', v_title), 'booking', v_ref);
    when 'returnPending' then
      perform private.notify(new.owner_id, 'booking_update', 'Return submitted',
        format('%s returned %s. Inspect it to release the deposit.', v_renter, v_title), 'booking', v_ref);
    when 'completed' then
      perform private.notify(new.renter_id, 'booking_update', 'Booking completed',
        format('%s is complete. Share a review to help other renters.', v_title), 'booking', v_ref);
      perform private.notify(new.owner_id, 'earnings', 'Earnings added',
        format('Earnings for %s (%s) were added to your balance.', v_title, v_ref), 'booking', v_ref);
    when 'disputed' then
      perform private.notify(case when v_actor = 'renter' then new.owner_id else new.renter_id end,
        'dispute', 'Issue reported', format('An issue was reported on booking %s (%s).', v_ref, v_title), 'booking', v_ref);
    else
      if v_actor in ('renter', 'system', 'admin') then
        perform private.notify(new.owner_id, 'booking_update', format('Booking %s updated', v_ref),
          format('%s is now %s.', v_title, private.status_label(new.status)), 'booking', v_ref);
      end if;
      if v_actor in ('owner', 'system', 'admin') then
        perform private.notify(new.renter_id, 'booking_update', format('Booking %s updated', v_ref),
          format('%s is now %s.', v_title, private.status_label(new.status)), 'booking', v_ref);
      end if;
  end case;
  return null;
end;
$$;

create or replace trigger bookings_after_status_change after update of status on public.bookings
  for each row execute function private.bookings_after_status_change();

-- Allowed transitions by listing type and actor (mirrors canTransitionBooking()).
create or replace function private.booking_transition_allowed(
  p_type public.listing_type, p_from public.booking_status, p_to public.booking_status, p_actor public.actor_role)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select exists (
    select 1
    from (values
      ('physical', 'pendingPayment',    'canceled',          'renter'),
      ('physical', 'requested',         'accepted',          'owner'),
      ('physical', 'requested',         'declined',          'owner'),
      ('physical', 'requested',         'canceled',          'renter'),
      ('physical', 'requested',         'canceled',          'owner'),
      ('physical', 'accepted',          'awaitingHandover',  'owner'),
      ('physical', 'accepted',          'active',            'owner'),
      ('physical', 'accepted',          'canceled',          'renter'),
      ('physical', 'accepted',          'canceled',          'owner'),
      ('physical', 'awaitingHandover',  'active',            'owner'),
      ('physical', 'awaitingHandover',  'canceled',          'renter'),
      ('physical', 'awaitingHandover',  'canceled',          'owner'),
      ('physical', 'active',            'returnPending',     'renter'),
      ('physical', 'active',            'returnPending',     'owner'),
      ('physical', 'active',            'disputed',          'renter'),
      ('physical', 'active',            'disputed',          'owner'),
      ('physical', 'returnPending',     'inspectionPending', 'owner'),
      ('physical', 'returnPending',     'completed',         'owner'),
      ('physical', 'returnPending',     'disputed',          'renter'),
      ('physical', 'returnPending',     'disputed',          'owner'),
      ('physical', 'inspectionPending', 'completed',         'owner'),
      ('physical', 'inspectionPending', 'disputed',          'renter'),
      ('physical', 'inspectionPending', 'disputed',          'owner'),
      ('service',  'pendingPayment',    'canceled',          'renter'),
      ('service',  'requested',         'accepted',          'owner'),
      ('service',  'requested',         'declined',          'owner'),
      ('service',  'requested',         'canceled',          'renter'),
      ('service',  'requested',         'canceled',          'owner'),
      ('service',  'accepted',          'scheduled',         'owner'),
      ('service',  'accepted',          'inProgress',        'owner'),
      ('service',  'accepted',          'completed',         'owner'),
      ('service',  'accepted',          'canceled',          'renter'),
      ('service',  'accepted',          'canceled',          'owner'),
      ('service',  'scheduled',         'inProgress',        'owner'),
      ('service',  'scheduled',         'completed',         'owner'),
      ('service',  'scheduled',         'canceled',          'renter'),
      ('service',  'scheduled',         'canceled',          'owner'),
      ('service',  'inProgress',        'completionPending', 'owner'),
      ('service',  'inProgress',        'completed',         'owner'),
      ('service',  'inProgress',        'disputed',          'renter'),
      ('service',  'inProgress',        'disputed',          'owner'),
      ('service',  'completionPending', 'completed',         'owner'),
      ('service',  'completionPending', 'completed',         'renter'),
      ('service',  'completionPending', 'disputed',          'renter'),
      ('service',  'completionPending', 'disputed',          'owner')
    ) as t(ltype, from_s, to_s, actor)
    where t.ltype = p_type::text and t.from_s = p_from::text and t.to_s = p_to::text and t.actor = p_actor::text)
$$;

-- Back to the pre-dispute status once no open disputes remain.
create or replace function private.restore_status_after_dispute(p_booking_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_prev public.booking_status;
begin
  if exists (select 1 from public.disputes d where d.booking_id = p_booking_id and d.status in ('open', 'under_review')) then
    return;
  end if;
  select h.from_status into v_prev
  from public.booking_status_history h
  where h.booking_id = p_booking_id and h.to_status = 'disputed'
  order by h.created_at desc
  limit 1;
  if v_prev is not null then
    update public.bookings set status = v_prev where id = p_booking_id and status = 'disputed';
  end if;
end;
$$;

-- -----------------------------------------------------------------------------
-- Reviews keep listing and store ratings current.
-- -----------------------------------------------------------------------------
create or replace function private.refresh_review_stats()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_listing uuid := coalesce(new.listing_id, old.listing_id);
  v_owner   uuid := coalesce(new.owner_id, old.owner_id);
begin
  update public.listings l
     set rating_average = coalesce((select round(avg(r.stars)::numeric, 2) from public.listing_reviews r
                                    where r.listing_id = v_listing and r.is_visible), 0),
         review_count   = (select count(*) from public.listing_reviews r
                           where r.listing_id = v_listing and r.is_visible)
   where l.id = v_listing;
  update public.owner_storefronts s
     set rating_average = coalesce((select round(avg(r.stars)::numeric, 2) from public.listing_reviews r
                                    where r.owner_id = v_owner and r.is_visible), 0),
         review_count   = (select count(*) from public.listing_reviews r
                           where r.owner_id = v_owner and r.is_visible)
   where s.owner_id = v_owner;
  return null;
end;
$$;

create or replace trigger refresh_review_stats after insert or update of stars, is_visible or delete on public.listing_reviews
  for each row execute function private.refresh_review_stats();

-- -----------------------------------------------------------------------------
-- Messages update the thread preview and notify the other participant
-- (one unread "New message" notification per conversation at a time).
-- -----------------------------------------------------------------------------
create or replace function private.messages_after_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key       text;
  v_sender    text;
  v_recipient uuid;
begin
  update public.conversations
     set last_message_at = greatest(last_message_at, new.created_at),
         last_message_preview = left(btrim(new.body), 160)
   where id = new.conversation_id
  returning conversation_key into v_key;

  if new.sender_id is not null then
    update public.conversation_participants
       set last_read_at = greatest(last_read_at, new.created_at)
     where conversation_id = new.conversation_id and user_id = new.sender_id;
  end if;

  if private.is_seeding() or new.is_system then
    return null;
  end if;

  select coalesce(s.store_name, p.display_name) into v_sender
  from public.profiles p
  left join public.owner_storefronts s on s.owner_id = p.id
  where p.id = new.sender_id;

  for v_recipient in
    select cp.user_id from public.conversation_participants cp
    where cp.conversation_id = new.conversation_id
      and cp.user_id is distinct from new.sender_id
      and not cp.is_muted
  loop
    if not exists (select 1 from public.notifications n
                   where n.user_id = v_recipient and n.type = 'message'
                     and n.target_id = v_key and not n.is_read) then
      perform private.notify(v_recipient, 'message', 'New message',
        format('%s: %s', coalesce(v_sender, 'Ovrino'), left(btrim(new.body), 120)), 'conversation', v_key);
    end if;
  end loop;
  return null;
end;
$$;

create or replace trigger messages_after_insert after insert on public.messages
  for each row execute function private.messages_after_insert();

-- =============================================================================
-- C. Money helpers
-- =============================================================================

create or replace function private.normalize_method(p_method text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case lower(btrim(coalesce(p_method, '')))
    when 'gcash' then 'gcash'
    when 'maya' then 'maya'
    when 'paymaya' then 'maya'
    when 'card' then 'card'
    when 'credit or debit card' then 'card'
    when 'credit card' then 'card'
    when 'debit card' then 'card'
    when 'online banking' then 'online_banking'
    when 'online_banking' then 'online_banking'
    when 'qrph' then 'qrph'
    when 'qr ph' then 'qrph'
    when 'grab_pay' then 'grab_pay'
    when 'grabpay' then 'grab_pay'
    else 'other'
  end
$$;

-- The deposit (or service retainer) starts being held once the booking is paid.
create or replace function private.ensure_booking_deposit(p_booking_id uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.booking_deposits (booking_id, amount, is_simulated)
  select b.id, b.deposit, b.is_simulated from public.bookings b
  where b.id = p_booking_id and b.deposit > 0
  on conflict (booking_id) do nothing
$$;

-- Owner ledger rows for a completed booking.
create or replace function private.create_booking_earnings(p_booking_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  b       public.bookings;
  v_avail timestamptz := now() + make_interval(days => private.setting_int('payout_hold_days', 3));
  v_ded   numeric;
begin
  select * into b from public.bookings where id = p_booking_id;
  if not found then return; end if;

  insert into public.owner_earnings (owner_id, booking_id, kind, gross, commission, net, status, available_at, is_simulated)
  values (b.owner_id, b.id, 'rental', b.subtotal - b.discount, b.owner_commission,
          b.subtotal - b.discount - b.owner_commission, 'pending', v_avail, b.is_simulated)
  on conflict (booking_id, kind) do nothing;

  if b.delivery_fee > 0 and private.setting_text('delivery_fee_recipient', 'owner') = 'owner' then
    insert into public.owner_earnings (owner_id, booking_id, kind, gross, commission, net, status, available_at, is_simulated)
    values (b.owner_id, b.id, 'delivery', b.delivery_fee, 0, b.delivery_fee, 'pending', v_avail, b.is_simulated)
    on conflict (booking_id, kind) do nothing;
  end if;

  select d.deduction into v_ded from public.booking_deposits d where d.booking_id = b.id;
  if coalesce(v_ded, 0) > 0 then
    insert into public.owner_earnings (owner_id, booking_id, kind, gross, commission, net, status, available_at, is_simulated)
    values (b.owner_id, b.id, 'deposit_deduction', v_ded, 0, v_ded, 'pending', v_avail, b.is_simulated)
    on conflict (booking_id, kind) do nothing;
  end if;
end;
$$;

create or replace function private.create_cancellation_earning(p_booking_id uuid, p_penalty numeric)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  b public.bookings;
  v_commission numeric;
begin
  select * into b from public.bookings where id = p_booking_id;
  if not found or coalesce(p_penalty, 0) <= 0 then return; end if;
  v_commission := least(round(p_penalty * private.setting_numeric('owner_commission_rate', 0.05), 0), p_penalty);
  insert into public.owner_earnings (owner_id, booking_id, kind, gross, commission, net, status, available_at, is_simulated)
  values (b.owner_id, b.id, 'cancellation_fee', p_penalty, v_commission, p_penalty - v_commission, 'pending',
          now() + make_interval(days => private.setting_int('payout_hold_days', 3)), b.is_simulated)
  on conflict (booking_id, kind) do nothing;
end;
$$;

-- Applies a refund outcome to the refund, its transaction and the booking.
create or replace function private.complete_refund(
  p_refund_id uuid, p_status public.refund_status, p_provider_ref text, p_message text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.payment_refunds;
  t public.payment_transactions;
begin
  update public.payment_refunds
     set status = p_status,
         provider_refund_ref = coalesce(p_provider_ref, provider_refund_ref),
         failure_message = case when p_status = 'failed' then left(p_message, 500) end,
         processed_at = case when p_status in ('succeeded', 'failed', 'canceled') then now() end
   where id = p_refund_id and status in ('pending', 'processing')
  returning * into r;
  if not found or p_status <> 'succeeded' then
    return;
  end if;

  update public.payment_transactions
     set refunded_amount = least(amount, refunded_amount + r.amount),
         status = case when refunded_amount + r.amount >= amount then 'refunded'::public.payment_status
                       else 'partially_refunded'::public.payment_status end
   where id = r.transaction_id
  returning * into t;

  update public.bookings
     set payment_status = case when t.refunded_amount >= t.amount then 'refunded'::public.booking_payment_status
                               else 'partially_refunded'::public.booking_payment_status end
   where id = r.booking_id;
end;
$$;

-- Creates a refund (idempotent per key). Simulated payments refund instantly;
-- live refunds stay 'pending' until the bookings-transition Edge Function runs.
create or replace function private.issue_refund(
  p_booking_id uuid, p_amount numeric, p_reason text, p_requested_by uuid, p_key text default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  t         public.payment_transactions;
  v_key     text := coalesce(p_key, p_booking_id::text || ':' || p_reason);
  v_id      uuid;
  v_open    numeric;
  v_amount  numeric := round(coalesce(p_amount, 0), 2);
begin
  if v_amount <= 0 then
    return null;
  end if;
  select r.id into v_id from public.payment_refunds r where r.idempotency_key = v_key;
  if found then
    return v_id;  -- already requested once
  end if;

  select * into t from public.payment_transactions
  where booking_id = p_booking_id and status in ('succeeded', 'partially_refunded')
  order by created_at desc
  limit 1
  for update;
  if not found then
    return null;  -- nothing was paid
  end if;

  select coalesce(sum(r.amount), 0) into v_open
  from public.payment_refunds r
  where r.transaction_id = t.id and r.status in ('pending', 'processing');
  v_amount := least(v_amount, t.amount - t.refunded_amount - v_open);
  if v_amount <= 0 then
    return null;
  end if;

  insert into public.payment_refunds (transaction_id, booking_id, amount, reason, status, idempotency_key, requested_by, is_simulated)
  values (t.id, p_booking_id, v_amount, p_reason, 'pending', v_key, p_requested_by, t.is_simulated)
  returning id into v_id;

  if t.is_simulated then
    perform private.complete_refund(v_id, 'succeeded', 'sim_' || replace(v_id::text, '-', ''), null);
  end if;
  return v_id;
end;
$$;

-- Refund and penalty when a booking is declined or canceled (rule D7).
create or replace function private.cancellation_refund(p_booking public.bookings, p_actor public.actor_role)
returns table (refund numeric, penalty numeric)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_terms public.booking_terms;
  v_free  integer;
  v_mode  text;
  v_days  integer;
  v_pen   numeric := 0;
begin
  if p_booking.payment_status not in ('paid', 'partially_refunded') then
    return query select 0::numeric, 0::numeric;
    return;
  end if;
  if p_actor <> 'renter' then
    return query select p_booking.total_due, 0::numeric;   -- owner/system/admin: full refund
    return;
  end if;

  select * into v_terms from public.booking_terms where id = p_booking.terms_id;
  v_free := coalesce(v_terms.free_cancellation_days, case when p_booking.listing_type = 'service' then 7 else 3 end);
  v_mode := coalesce(v_terms.late_cancellation_penalty, case when p_booking.listing_type = 'service' then 'retainer' else 'one_unit' end);
  v_days := p_booking.start_date - (now() at time zone private.setting_text('timezone', 'Asia/Manila'))::date;

  if v_days >= v_free or v_mode = 'none' then
    v_pen := 0;
  elsif v_mode = 'one_unit' then
    v_pen := least(p_booking.subtotal, p_booking.unit_price * p_booking.quantity);
  elsif v_mode = 'retainer' then
    v_pen := p_booking.deposit;
  end if;
  return query select greatest(p_booking.total_due - v_pen, 0), v_pen;
end;
$$;

-- Creates a stock hold (pendingPayment) with server-side pricing.
create or replace function private.create_booking_hold(
  p_renter_id   uuid,
  p_listing_id  uuid,
  p_start_at    timestamptz,
  p_end_at      timestamptz,
  p_quantity    integer,
  p_fulfillment text,
  p_notes       text,
  p_simulated   boolean)
returns public.bookings
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tz        text := private.setting_text('timezone', 'Asia/Manila');
  v_profile   public.profiles;
  v_listing   public.listings;
  v_terms     public.booking_terms;
  v_start     date;
  v_end       date;
  v_today     date := (now() at time zone private.setting_text('timezone', 'Asia/Manila'))::date;
  v_qty       integer;
  v_units     integer;
  v_subtotal  numeric;
  v_fee       numeric;
  v_comm      numeric;
  v_delivery  numeric;
  v_deposit   numeric;
  v_snapshot  text;
  v_booking   public.bookings;
begin
  select * into v_profile from public.profiles where id = p_renter_id;
  if not found or v_profile.account_type is distinct from 'renter' then
    perform private.fail('RENTER_ONLY', 'Switch to a renter account to book this listing.');
  end if;
  if v_profile.account_status <> 'active' then
    perform private.fail('ACCOUNT_INACTIVE', 'This account cannot book right now.');
  end if;
  if private.setting_bool('require_verified_renter', true) and v_profile.verification_status <> 'approved' then
    perform private.fail('VERIFICATION_REQUIRED', 'Booking unlocks once your verification is approved.');
  end if;

  select * into v_listing from public.listings where id = p_listing_id;
  if not found or v_listing.status <> 'active' or v_listing.moderation_status <> 'approved'
     or not private.owner_is_public(v_listing.owner_id) then
    perform private.fail('LISTING_UNAVAILABLE', 'This listing is not available for booking.');
  end if;
  if v_listing.owner_id = p_renter_id then
    perform private.fail('OWN_LISTING', 'You cannot book your own listing.');
  end if;
  if p_fulfillment is null or not (p_fulfillment = any (v_listing.delivery_methods)) then
    perform private.fail('INVALID_FULFILLMENT', 'Choose how you will get the item or service.');
  end if;
  if p_start_at is null then
    perform private.fail('INVALID_DATES', 'Pick a start date.');
  end if;

  v_start := (p_start_at at time zone v_tz)::date;
  v_end   := (coalesce(p_end_at, p_start_at) at time zone v_tz)::date;
  if v_listing.type = 'service' then
    v_end := v_start;
    v_qty := 1;
  else
    v_qty := greatest(coalesce(p_quantity, 1), 1);
  end if;
  if v_end < v_start then
    perform private.fail('INVALID_DATES', 'Pick a return day on or after the start day.');
  end if;
  if v_start < v_today then
    perform private.fail('DATES_IN_PAST', 'Pick dates from today onward.');
  end if;
  if v_end - v_start + 1 > private.setting_int('max_booking_days', 90) then
    perform private.fail('RANGE_TOO_LONG', format('Bookings can be at most %s days long.', private.setting_int('max_booking_days', 90)));
  end if;

  select * into v_terms from public.booking_terms where id = v_listing.terms_id;
  v_units := case when v_listing.type = 'service' then 1 else v_end - v_start + 1 end;
  if v_listing.type = 'physical' and v_units < coalesce(v_terms.minimum_duration, 1) then
    perform private.fail('TOO_SHORT', format('This listing needs at least %s days.', v_terms.minimum_duration));
  end if;
  if (select count(*) from public.bookings b
      where b.renter_id = p_renter_id and b.status = 'pendingPayment' and b.hold_expires_at > now())
     >= private.setting_int('max_active_holds', 3) then
    perform private.fail('TOO_MANY_HOLDS', 'Finish or cancel your other checkouts first.');
  end if;

  -- Pricing: identical to the app's quote functions.
  v_subtotal := case when v_listing.type = 'service' then v_listing.base_price
                     else v_listing.base_price * v_units * v_qty end;
  v_fee      := round(v_subtotal * private.setting_numeric('renter_fee_rate', 0.05), 0);
  v_comm     := least(round(v_subtotal * private.setting_numeric('owner_commission_rate', 0.05), 0), v_subtotal);
  v_delivery := case when p_fulfillment = 'Delivery'
                     then coalesce(v_listing.delivery_fee, private.setting_numeric('delivery_fee', 150)) else 0 end;
  v_deposit  := case when v_listing.type = 'service' then v_listing.deposit_amount
                     else v_listing.deposit_amount * v_qty end;
  v_snapshot := case when v_terms.id is null then ''
                     when v_listing.type = 'service'
                       then btrim(concat_ws(' ', v_terms.cancellation_policy, v_terms.deposit_policy, v_terms.service_policy))
                     else btrim(concat_ws(' ', v_terms.cancellation_policy, v_terms.late_policy, v_terms.damage_policy, v_terms.deposit_policy)) end;

  insert into public.bookings (
    listing_id, renter_id, owner_id, listing_type, start_at, end_at, start_date, end_date, quantity,
    fulfillment, status, hold_expires_at, payment_status, unit_price, units, subtotal, renter_fee,
    owner_commission, delivery_fee, deposit, discount, total_due, currency, terms_id, terms_snapshot,
    notes, is_simulated)
  values (
    v_listing.id, p_renter_id, v_listing.owner_id, v_listing.type, p_start_at,
    greatest(coalesce(p_end_at, p_start_at), p_start_at), v_start, v_end, v_qty,
    p_fulfillment, 'pendingPayment', now() + make_interval(mins => private.setting_int('hold_minutes', 15)), 'pending',
    v_listing.base_price, v_units, v_subtotal, v_fee, v_comm, v_delivery, v_deposit, 0,
    v_subtotal + v_fee + v_delivery + v_deposit, private.setting_text('currency', 'PHP'), v_terms.id, v_snapshot,
    left(btrim(coalesce(p_notes, '')), 1000), p_simulated)
  returning * into v_booking;
  return v_booking;
end;
$$;

-- Marks a payment succeeded and turns the hold into a request (idempotent).
create or replace function private.confirm_payment_internal(p_tx_id uuid, p_provider_ref text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  t    public.payment_transactions;
  b    public.bookings;
  v_ok boolean := true;
begin
  select * into t from public.payment_transactions where id = p_tx_id for update;
  if not found then
    perform private.fail('NOT_FOUND', 'Payment not found.');
  end if;
  select * into b from public.bookings where id = t.booking_id for update;
  if t.status in ('succeeded', 'partially_refunded', 'refunded') then
    return jsonb_build_object('status', t.status, 'reference_code', b.reference_code, 'booking_status', b.status, 'replayed', true);
  end if;

  update public.payment_transactions
     set status = 'succeeded', paid_at = now(),
         provider_payment_ref = coalesce(p_provider_ref, provider_payment_ref),
         failure_code = null, failure_message = null
   where id = t.id;

  perform private.set_actor('system', 'Payment confirmed');
  if b.status in ('pendingPayment', 'expired') then
    begin
      update public.bookings
         set status = 'requested', payment_status = 'paid', hold_expires_at = null
       where id = b.id;
    exception when sqlstate 'P0001' then
      -- The stock was taken after the hold expired: cancel and refund in full.
      update public.bookings
         set status = 'canceled', payment_status = 'paid', hold_expires_at = null,
             cancel_reason = 'The dates were no longer available when the payment arrived.'
       where id = b.id;
      perform private.issue_refund(b.id, t.amount, 'late_payment', null, b.id::text || ':late_payment');
      v_ok := false;
    end;
  else
    -- Paid after the renter canceled: keep the record and refund it.
    update public.bookings set payment_status = 'paid' where id = b.id;
    if b.status in ('canceled', 'declined') then
      perform private.issue_refund(b.id, t.amount, 'late_payment', null, b.id::text || ':late_payment');
      v_ok := false;
    end if;
  end if;

  select * into b from public.bookings where id = b.id;
  return jsonb_build_object('status', 'succeeded', 'reference_code', b.reference_code,
                            'booking_status', b.status, 'booking_confirmed', v_ok, 'replayed', false);
end;
$$;

create or replace function private.fail_payment_internal(
  p_tx_id uuid, p_status public.payment_status, p_code text, p_message text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  t public.payment_transactions;
begin
  if p_status not in ('failed', 'canceled', 'expired') then
    perform private.fail('INVALID_INPUT', 'Status must be failed, canceled or expired.');
  end if;
  update public.payment_transactions
     set status = p_status, failure_code = left(p_code, 100), failure_message = left(p_message, 500)
   where id = p_tx_id and status in ('pending', 'processing')
  returning * into t;
  if not found then
    return jsonb_build_object('updated', false);
  end if;
  perform private.set_actor('system', coalesce(p_message, 'Payment ' || p_status::text));
  update public.bookings
     set status = case when p_status = 'canceled' then 'canceled'::public.booking_status else 'expired'::public.booking_status end,
         payment_status = 'unpaid', hold_expires_at = null
   where id = t.booking_id and status = 'pendingPayment';
  return jsonb_build_object('updated', true, 'status', p_status);
end;
$$;

-- =============================================================================
-- D. App RPCs (authenticated users; each function checks the caller itself)
-- =============================================================================

-- Everything the app needs after sign-in, in one call.
create or replace function public.get_my_account()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select case when (select auth.uid()) is null then null else jsonb_build_object(
    'user_id', (select auth.uid()),
    'email', (select u.email from auth.users u where u.id = (select auth.uid())),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = (select auth.uid())),
    'renter', (select to_jsonb(r) from public.renter_profiles r where r.user_id = (select auth.uid())),
    'owner', (select to_jsonb(o) from public.owner_profiles o where o.user_id = (select auth.uid())),
    'storefront', (select to_jsonb(s) from public.owner_storefronts s where s.owner_id = (select auth.uid())),
    'payout_account', (select to_jsonb(a) from public.owner_payout_accounts a
                       where a.owner_id = (select auth.uid()) and a.is_default),
    'latest_verification', (select jsonb_build_object('id', v.id, 'kind', v.kind, 'document_type', v.document_type,
                                                      'status', v.status, 'rejection_reason', v.rejection_reason,
                                                      'submitted_at', v.submitted_at, 'is_simulated', v.is_simulated)
                            from public.verification_requests v
                            where v.user_id = (select auth.uid())
                            order by v.submitted_at desc limit 1),
    'settings', (select jsonb_object_agg(s.key, s.value) from public.platform_settings s where s.is_public))
  end
$$;

-- Demo-payment checkout: hold + simulated payment + request, in one transaction.
-- In live payment mode the app calls the payments-initiate Edge Function instead.
create or replace function public.start_checkout(
  p_listing_id      uuid,
  p_start_at        timestamptz,
  p_end_at          timestamptz,
  p_quantity        integer,
  p_fulfillment     text,
  p_notes           text,
  p_method          text,
  p_idempotency_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  t     public.payment_transactions;
  b     public.bookings;
begin
  if v_uid is null then
    perform private.fail('AUTH_REQUIRED', 'Sign in to book.');
  end if;
  if private.payment_mode() <> 'demo' then
    perform private.fail('USE_EDGE_FUNCTION', 'Live payments run through the payments-initiate Edge Function.');
  end if;
  if char_length(coalesce(p_idempotency_key, '')) < 8 then
    perform private.fail('INVALID_INPUT', 'A checkout key of at least 8 characters is required.');
  end if;

  select * into t from public.payment_transactions where payer_id = v_uid and idempotency_key = p_idempotency_key;
  if found then
    select * into b from public.bookings where id = t.booking_id;
    return jsonb_build_object('booking_id', b.id, 'reference_code', b.reference_code, 'transaction_id', t.id,
                              'status', t.status, 'booking_status', b.status, 'is_simulated', true,
                              'total_due', b.total_due, 'replayed', true);
  end if;

  b := private.create_booking_hold(v_uid, p_listing_id, p_start_at, p_end_at, p_quantity, p_fulfillment, p_notes, true);

  insert into public.payment_transactions (booking_id, payer_id, owner_id, provider, method_type, amount, currency,
                                           status, idempotency_key, is_simulated, metadata)
  values (b.id, v_uid, b.owner_id, 'demo', private.normalize_method(p_method), b.total_due, b.currency,
          'pending', p_idempotency_key, true, jsonb_build_object('method_label', left(coalesce(p_method, ''), 60)))
  returning * into t;

  perform private.confirm_payment_internal(t.id, 'sim_' || replace(t.id::text, '-', ''));
  select * into b from public.bookings where id = b.id;
  return jsonb_build_object('booking_id', b.id, 'reference_code', b.reference_code, 'transaction_id', t.id,
                            'status', 'succeeded', 'booking_status', b.status, 'is_simulated', true,
                            'total_due', b.total_due, 'replayed', false);
end;
$$;

-- Generic status change with actor rules and refunds (accept, decline, cancel, …).
create or replace function public.transition_booking(
  p_booking_ref text, p_to_status public.booking_status, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid       uuid := (select auth.uid());
  b           public.bookings;
  v_actor     public.actor_role;
  v_refund    numeric := 0;
  v_penalty   numeric := 0;
  v_refund_id uuid;
begin
  if v_uid is null then perform private.fail('AUTH_REQUIRED', 'Sign in first.'); end if;
  select * into b from public.bookings where reference_code = p_booking_ref for update;
  if not found then perform private.fail('NOT_FOUND', 'Booking not found.'); end if;

  if v_uid = b.renter_id then v_actor := 'renter';
  elsif v_uid = b.owner_id then v_actor := 'owner';
  else perform private.fail('NOT_ALLOWED', 'You are not part of this booking.');
  end if;
  if not private.is_active_user() then perform private.fail('ACCOUNT_INACTIVE', 'This account cannot make changes right now.'); end if;
  if not private.booking_transition_allowed(b.listing_type, b.status, p_to_status, v_actor) then
    perform private.fail('INVALID_TRANSITION', 'That change is not available for this booking.');
  end if;
  if b.listing_type = 'physical' and p_to_status = 'completed' then
    perform private.fail('USE_INSPECTION', 'Complete the return inspection to finish this rental.');
  end if;

  perform private.set_actor(v_actor, p_reason);

  if p_to_status in ('declined', 'canceled') then
    select r.refund, r.penalty into v_refund, v_penalty
    from private.cancellation_refund(b, case when p_to_status = 'declined' then 'owner'::public.actor_role else v_actor end) r;

    update public.bookings
       set status = p_to_status, canceled_by = v_uid,
           cancel_reason = nullif(left(btrim(coalesce(p_reason, '')), 500), ''),
           hold_expires_at = null
     where id = b.id;

    if v_refund > 0 then
      v_refund_id := private.issue_refund(b.id, v_refund,
                       case when p_to_status = 'declined' then 'decline' else 'cancellation' end, v_uid, null);
    end if;
    if v_penalty > 0 then
      perform private.create_cancellation_earning(b.id, v_penalty);
    end if;
    update public.booking_deposits
       set status = case when v_penalty > 0 and b.listing_type = 'service' then 'forfeited'::public.deposit_status
                         else 'refunded'::public.deposit_status end,
           refund_amount = case when v_penalty > 0 and b.listing_type = 'service' then 0 else amount end,
           settled_at = now()
     where booking_id = b.id and status = 'held';
  else
    update public.bookings set status = p_to_status where id = b.id;
  end if;

  return jsonb_build_object('reference_code', b.reference_code, 'status', p_to_status,
                            'refund_amount', v_refund, 'refund_id', v_refund_id, 'penalty', v_penalty);
end;
$$;

-- Shared check used by the inspection / completion RPCs below.
create or replace function private.load_booking_for(p_booking_ref text, p_role public.actor_role)
returns public.bookings
language plpgsql
security definer
set search_path = ''
as $$
declare
  b public.bookings;
begin
  if (select auth.uid()) is null then perform private.fail('AUTH_REQUIRED', 'Sign in first.'); end if;
  select * into b from public.bookings where reference_code = p_booking_ref for update;
  if not found then perform private.fail('NOT_FOUND', 'Booking not found.'); end if;
  if (p_role = 'owner' and b.owner_id <> (select auth.uid()))
     or (p_role = 'renter' and b.renter_id <> (select auth.uid())) then
    perform private.fail('NOT_ALLOWED', 'Only the ' || p_role::text || ' of this booking can do that.');
  end if;
  if not private.is_active_user() then perform private.fail('ACCOUNT_INACTIVE', 'This account cannot make changes right now.'); end if;
  return b;
end;
$$;

create or replace function private.assert_evidence_paths(p_booking_id uuid, p_paths text[])
returns void
language plpgsql
stable
set search_path = ''
as $$
declare
  v_path text;
begin
  foreach v_path in array coalesce(p_paths, '{}'::text[]) loop
    if v_path not like p_booking_id::text || '/' || (select auth.uid())::text || '/%' then
      perform private.fail('INVALID_INPUT', 'Photos must be uploaded to this booking''s evidence folder.');
    end if;
  end loop;
end;
$$;

-- Owner hands the item over: checklist + status active.
create or replace function public.confirm_handover(
  p_booking_ref text, p_accessories_complete boolean default true, p_condition_text text default '',
  p_checklist jsonb default '{}'::jsonb, p_photo_paths text[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b public.bookings := private.load_booking_for(p_booking_ref, 'owner');
begin
  if b.listing_type <> 'physical' or b.status not in ('accepted', 'awaitingHandover') then
    perform private.fail('INVALID_TRANSITION', 'That change is not available for this booking.');
  end if;
  perform private.assert_evidence_paths(b.id, p_photo_paths);
  insert into public.booking_inspections (booking_id, inspection_type, checklist, accessories_complete, condition_text, photo_paths, inspected_by)
  values (b.id, 'handover', coalesce(p_checklist, '{}'::jsonb), coalesce(p_accessories_complete, true),
          left(coalesce(p_condition_text, ''), 120), coalesce(p_photo_paths, '{}'), (select auth.uid()));
  perform private.set_actor('owner', 'Handover confirmed');
  update public.bookings set status = 'active' where id = b.id;
  return jsonb_build_object('reference_code', b.reference_code, 'status', 'active');
end;
$$;

-- Renter (or owner) records the return: checklist + status returnPending.
create or replace function public.request_return(
  p_booking_ref text, p_checklist jsonb default '{}'::jsonb, p_photo_paths text[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  b       public.bookings;
  v_actor public.actor_role;
begin
  if v_uid is null then perform private.fail('AUTH_REQUIRED', 'Sign in first.'); end if;
  select * into b from public.bookings where reference_code = p_booking_ref for update;
  if not found then perform private.fail('NOT_FOUND', 'Booking not found.'); end if;
  if v_uid = b.renter_id then v_actor := 'renter';
  elsif v_uid = b.owner_id then v_actor := 'owner';
  else perform private.fail('NOT_ALLOWED', 'You are not part of this booking.');
  end if;
  if b.listing_type <> 'physical' or b.status <> 'active' then
    perform private.fail('INVALID_TRANSITION', 'That change is not available for this booking.');
  end if;
  perform private.assert_evidence_paths(b.id, p_photo_paths);
  insert into public.booking_inspections (booking_id, inspection_type, checklist, photo_paths, inspected_by)
  values (b.id, 'renter_return', coalesce(p_checklist, '{}'::jsonb), coalesce(p_photo_paths, '{}'), v_uid);
  perform private.set_actor(v_actor, 'Return submitted');
  update public.bookings set status = 'returnPending' where id = b.id;
  return jsonb_build_object('reference_code', b.reference_code, 'status', 'returnPending');
end;
$$;

-- Owner inspects the return, settles the deposit and completes the rental.
create or replace function public.complete_return_inspection(
  p_booking_ref text, p_accessories_complete boolean default true, p_condition_text text default '',
  p_damage_notes text default '', p_deduction numeric default 0, p_photo_paths text[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b           public.bookings := private.load_booking_for(p_booking_ref, 'owner');
  v_deposit   numeric;
  v_deduction numeric := round(coalesce(p_deduction, 0), 2);
  v_refund    numeric;
  v_refund_id uuid;
begin
  if b.listing_type <> 'physical' or b.status not in ('active', 'returnPending', 'inspectionPending') then
    perform private.fail('INVALID_TRANSITION', 'That change is not available for this booking.');
  end if;
  perform private.assert_evidence_paths(b.id, p_photo_paths);
  perform private.ensure_booking_deposit(b.id);
  select d.amount into v_deposit from public.booking_deposits d where d.booking_id = b.id;
  v_deposit := coalesce(v_deposit, 0);
  if v_deduction < 0 or v_deduction > v_deposit then
    perform private.fail('INVALID_INPUT', format('The deduction must be between 0 and the deposit (PHP %s).', v_deposit));
  end if;
  if v_deduction > 0 and char_length(btrim(coalesce(p_damage_notes, ''))) < 3 then
    perform private.fail('INVALID_INPUT', 'Describe the damage or missing items to deduct from the deposit.');
  end if;
  v_refund := v_deposit - v_deduction;

  insert into public.booking_inspections (booking_id, inspection_type, accessories_complete, condition_text,
                                          damage_notes, deduction_amount, photo_paths, inspected_by)
  values (b.id, 'return', coalesce(p_accessories_complete, true), left(coalesce(p_condition_text, ''), 120),
          left(coalesce(p_damage_notes, ''), 2000), v_deduction, coalesce(p_photo_paths, '{}'), (select auth.uid()));

  update public.booking_deposits
     set deduction = v_deduction, refund_amount = v_refund, reason = left(coalesce(p_damage_notes, ''), 500),
         status = case when v_deposit = 0 then 'released'::public.deposit_status
                       when v_deduction = 0 then 'released'::public.deposit_status
                       when v_refund = 0 then 'forfeited'::public.deposit_status
                       else 'partially_released'::public.deposit_status end,
         settled_at = now()
   where booking_id = b.id;

  if v_refund > 0 then
    v_refund_id := private.issue_refund(b.id, v_refund, 'deposit_release', (select auth.uid()), null);
  end if;

  perform private.set_actor('owner', 'Return inspection completed');
  update public.bookings set status = 'completed' where id = b.id;
  return jsonb_build_object('reference_code', b.reference_code, 'status', 'completed',
                            'deposit_refund', v_refund, 'deduction', v_deduction, 'refund_id', v_refund_id);
end;
$$;

-- Owner completes a service; the retainer is released back to the renter.
create or replace function public.complete_service(p_booking_ref text, p_checklist jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b           public.bookings := private.load_booking_for(p_booking_ref, 'owner');
  v_deposit   numeric;
  v_refund_id uuid;
begin
  if b.listing_type <> 'service' or b.status not in ('accepted', 'scheduled', 'inProgress', 'completionPending') then
    perform private.fail('INVALID_TRANSITION', 'That change is not available for this booking.');
  end if;
  insert into public.booking_inspections (booking_id, inspection_type, checklist, inspected_by)
  values (b.id, 'service_completion', coalesce(p_checklist, '{}'::jsonb), (select auth.uid()));

  perform private.ensure_booking_deposit(b.id);
  select d.amount into v_deposit from public.booking_deposits d where d.booking_id = b.id and d.status = 'held';
  if coalesce(v_deposit, 0) > 0 then
    update public.booking_deposits set refund_amount = amount, status = 'released', settled_at = now()
    where booking_id = b.id;
    v_refund_id := private.issue_refund(b.id, v_deposit, 'deposit_release', (select auth.uid()), null);
  end if;

  perform private.set_actor('owner', 'Service completed');
  update public.bookings set status = 'completed' where id = b.id;
  return jsonb_build_object('reference_code', b.reference_code, 'status', 'completed', 'retainer_refund', coalesce(v_deposit, 0));
end;
$$;

-- One review per completed booking, by its renter.
create or replace function public.leave_review(p_booking_ref text, p_stars integer, p_comment text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b       public.bookings := private.load_booking_for(p_booking_ref, 'renter');
  v_id    uuid;
  v_title text;
  v_name  text;
begin
  if b.status <> 'completed' then
    perform private.fail('NOT_COMPLETED', 'You can review a booking once it is completed.');
  end if;
  if exists (select 1 from public.listing_reviews r where r.booking_id = b.id) then
    perform private.fail('ALREADY_REVIEWED', 'You already reviewed this booking.');
  end if;
  if p_stars is null or p_stars not between 1 and 5 then
    perform private.fail('INVALID_INPUT', 'Choose 1 to 5 stars.');
  end if;
  if char_length(btrim(coalesce(p_comment, ''))) < 5 then
    perform private.fail('INVALID_INPUT', 'Write a few words about your experience.');
  end if;

  insert into public.listing_reviews (booking_id, listing_id, author_id, owner_id, stars, comment)
  values (b.id, b.listing_id, b.renter_id, b.owner_id, p_stars, left(btrim(p_comment), 2000))
  returning id into v_id;

  select l.title into v_title from public.listings l where l.id = b.listing_id;
  select p.display_name into v_name from public.profiles p where p.id = b.renter_id;
  perform private.notify(b.owner_id, 'review', 'New review',
    format('%s rated %s %s stars.', v_name, v_title, p_stars), 'listing', b.listing_id::text);
  return jsonb_build_object('review_id', v_id);
end;
$$;

create or replace function public.respond_review(p_review_id uuid, p_response text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.listing_reviews
     set owner_response = nullif(left(btrim(coalesce(p_response, '')), 2000), ''), owner_responded_at = now()
   where id = p_review_id and owner_id = (select auth.uid());
  if not found then perform private.fail('NOT_ALLOWED', 'Only the owner can respond to this review.'); end if;
  return jsonb_build_object('review_id', p_review_id);
end;
$$;

-- Report an issue (Renter_ReportIssue). Running bookings move to 'disputed'.
create or replace function public.create_dispute(
  p_booking_ref text, p_type text, p_description text, p_evidence_paths text[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  b       public.bookings;
  v_actor public.actor_role;
  v_id    uuid;
begin
  if v_uid is null then perform private.fail('AUTH_REQUIRED', 'Sign in first.'); end if;
  select * into b from public.bookings where reference_code = p_booking_ref for update;
  if not found then perform private.fail('NOT_FOUND', 'Booking not found.'); end if;
  if v_uid = b.renter_id then v_actor := 'renter';
  elsif v_uid = b.owner_id then v_actor := 'owner';
  else perform private.fail('NOT_ALLOWED', 'You are not part of this booking.');
  end if;
  if char_length(btrim(coalesce(p_description, ''))) < 10 then
    perform private.fail('INVALID_INPUT', 'Add at least 10 characters so the other party understands the issue.');
  end if;
  if (select count(*) from public.disputes d where d.booking_id = b.id and d.status in ('open', 'under_review')) >= 3 then
    perform private.fail('TOO_MANY_DISPUTES', 'This booking already has open reports.');
  end if;
  perform private.assert_evidence_paths(b.id, p_evidence_paths);

  insert into public.disputes (booking_id, reporter_id, type, description, evidence_paths)
  values (b.id, v_uid, left(coalesce(nullif(btrim(p_type), ''), 'Other'), 60), left(btrim(p_description), 4000),
          coalesce(p_evidence_paths, '{}'))
  returning id into v_id;

  if b.status in ('active', 'returnPending', 'inspectionPending', 'inProgress', 'completionPending') then
    perform private.set_actor(v_actor, 'Issue reported');
    update public.bookings set status = 'disputed' where id = b.id;
  else
    perform private.notify(case when v_actor = 'renter' then b.owner_id else b.renter_id end,
      'dispute', 'Issue reported', format('An issue was reported on booking %s.', b.reference_code), 'booking', b.reference_code);
  end if;
  return jsonb_build_object('dispute_id', v_id, 'status', 'open');
end;
$$;

-- The other party answers a report (the owner's "Respond" action).
create or replace function public.respond_dispute(p_dispute_id uuid, p_response text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  d     public.disputes;
  b     public.bookings;
begin
  select * into d from public.disputes where id = p_dispute_id for update;
  if not found then perform private.fail('NOT_FOUND', 'Report not found.'); end if;
  select * into b from public.bookings where id = d.booking_id;
  if v_uid is null or v_uid = d.reporter_id or v_uid not in (b.renter_id, b.owner_id) then
    perform private.fail('NOT_ALLOWED', 'Only the other party of the booking can respond.');
  end if;
  if d.status not in ('open', 'under_review') then
    perform private.fail('INVALID_STATE', 'This report is already closed.');
  end if;
  if char_length(btrim(coalesce(p_response, ''))) < 3 then
    perform private.fail('INVALID_INPUT', 'Write a short response.');
  end if;
  update public.disputes set owner_response = left(btrim(p_response), 2000), status = 'under_review' where id = d.id;
  perform private.notify(d.reporter_id, 'dispute', 'Response to your report',
    format('Booking %s: %s', b.reference_code, left(btrim(p_response), 200)), 'booking', b.reference_code);
  return jsonb_build_object('dispute_id', d.id, 'status', 'under_review');
end;
$$;

-- The reporter closes their own report (resolved between the parties).
create or replace function public.close_dispute(p_dispute_id uuid, p_resolution text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  d public.disputes;
  b public.bookings;
begin
  select * into d from public.disputes where id = p_dispute_id for update;
  if not found or d.reporter_id <> (select auth.uid()) then
    perform private.fail('NOT_ALLOWED', 'Only the person who reported the issue can close it.');
  end if;
  if d.status not in ('open', 'under_review') then
    perform private.fail('INVALID_STATE', 'This report is already closed.');
  end if;
  update public.disputes
     set status = 'resolved', resolution = coalesce(nullif(left(btrim(coalesce(p_resolution, '')), 2000), ''), 'Resolved by the reporter'),
         resolved_by = (select auth.uid()), resolved_at = now()
   where id = d.id;
  select * into b from public.bookings where id = d.booking_id;
  perform private.set_actor(case when d.reporter_id = b.renter_id then 'renter'::public.actor_role else 'owner'::public.actor_role end, 'Issue resolved');
  perform private.restore_status_after_dispute(d.booking_id);
  return jsonb_build_object('dispute_id', d.id, 'status', 'resolved');
end;
$$;

-- Opens (or returns) the renter-owner thread for a listing.
create or replace function public.open_conversation(
  p_listing_id uuid, p_renter_id uuid default null, p_booking_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid     uuid := (select auth.uid());
  l         public.listings;
  v_renter  uuid;
  v_booking uuid;
  c         public.conversations;
begin
  if v_uid is null then perform private.fail('AUTH_REQUIRED', 'Sign in to send messages.'); end if;
  if not private.is_active_user() then perform private.fail('ACCOUNT_INACTIVE', 'This account cannot send messages right now.'); end if;
  select * into l from public.listings where id = p_listing_id;
  if not found then perform private.fail('NOT_FOUND', 'Listing not found.'); end if;

  if private.is_renter() then
    v_renter := v_uid;
    if not ((l.status = 'active' and l.moderation_status = 'approved' and private.owner_is_public(l.owner_id))
            or exists (select 1 from public.bookings b where b.listing_id = l.id and b.renter_id = v_uid)) then
      perform private.fail('LISTING_UNAVAILABLE', 'This listing is not available.');
    end if;
  elsif private.is_owner() and l.owner_id = v_uid then
    v_renter := p_renter_id;
    if v_renter is null
       or not (exists (select 1 from public.bookings b where b.listing_id = l.id and b.renter_id = v_renter)
               or exists (select 1 from public.conversations x where x.listing_id = l.id and x.renter_id = v_renter)) then
      perform private.fail('NOT_ALLOWED', 'You can message renters who booked or contacted you about this listing.');
    end if;
  else
    perform private.fail('NOT_ALLOWED', 'Only renters and the listing owner can chat about this listing.');
  end if;

  if p_booking_ref is not null then
    select b.id into v_booking from public.bookings b
    where b.reference_code = p_booking_ref and b.listing_id = l.id and b.renter_id = v_renter;
  end if;

  insert into public.conversations as cv (renter_id, owner_id, listing_id, booking_id)
  values (v_renter, l.owner_id, l.id, v_booking)
  on conflict (renter_id, listing_id) do update
    set booking_id = coalesce(cv.booking_id, excluded.booking_id)
  returning * into c;

  insert into public.conversation_participants (conversation_id, user_id, role)
  values (c.id, v_renter, 'renter'), (c.id, l.owner_id, 'owner')
  on conflict (conversation_id, user_id) do nothing;

  return jsonb_build_object('conversation_id', c.id, 'conversation_key', c.conversation_key);
end;
$$;

create or replace function public.send_message(
  p_conversation_key text, p_body text, p_client_message_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  c     public.conversations;
  m     public.messages;
begin
  if v_uid is null then perform private.fail('AUTH_REQUIRED', 'Sign in to send messages.'); end if;
  if not private.is_active_user() then perform private.fail('ACCOUNT_INACTIVE', 'This account cannot send messages right now.'); end if;
  select * into c from public.conversations where conversation_key = p_conversation_key;
  if not found or not exists (select 1 from public.conversation_participants cp
                              where cp.conversation_id = c.id and cp.user_id = v_uid) then
    perform private.fail('NOT_ALLOWED', 'You are not part of this conversation.');
  end if;
  if char_length(btrim(coalesce(p_body, ''))) not between 1 and 4000 then
    perform private.fail('INVALID_INPUT', 'Messages must be 1 to 4000 characters.');
  end if;
  if p_client_message_id is not null then
    select * into m from public.messages where sender_id = v_uid and client_message_id = p_client_message_id;
    if found then
      return jsonb_build_object('message_id', m.id, 'created_at', m.created_at, 'replayed', true);
    end if;
  end if;
  insert into public.messages (conversation_id, sender_id, body, client_message_id)
  values (c.id, v_uid, btrim(p_body), p_client_message_id)
  returning * into m;
  return jsonb_build_object('message_id', m.id, 'created_at', m.created_at, 'replayed', false);
end;
$$;

create or replace function public.mark_conversation_read(p_conversation_key text)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_at timestamptz;
begin
  update public.conversation_participants cp
     set last_read_at = now()
    from public.conversations c
   where c.id = cp.conversation_id and c.conversation_key = p_conversation_key
     and cp.user_id = (select auth.uid())
  returning cp.last_read_at into v_at;
  if v_at is null then perform private.fail('NOT_ALLOWED', 'You are not part of this conversation.'); end if;
  update public.notifications set is_read = true
   where user_id = (select auth.uid()) and target_type = 'conversation' and target_id = p_conversation_key and not is_read;
  return v_at;
end;
$$;

create or replace function public.mark_notifications_read(p_ids uuid[] default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  update public.notifications set is_read = true
   where user_id = (select auth.uid()) and not is_read and (p_ids is null or id = any (p_ids));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

create or replace function public.toggle_saved_listing(p_listing_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if not private.is_renter() then perform private.fail('RENTER_ONLY', 'Saving listings is for renter accounts.'); end if;
  delete from public.saved_listings where user_id = v_uid and listing_id = p_listing_id;
  if found then
    return false;
  end if;
  if not exists (select 1 from public.listings l where l.id = p_listing_id) then
    perform private.fail('NOT_FOUND', 'Listing not found.');
  end if;
  insert into public.saved_listings (user_id, listing_id) values (v_uid, p_listing_id);
  return true;
end;
$$;

-- Create or update a listing (the wizard). Status changes use set_listing_status.
-- p_listing keys: id, type, category (slug), terms_id (uuid or t_rental/t_service),
-- title, description, condition, specifications, quantity_total, pricing_unit,
-- base_price, deposit_amount, location_label, delivery_methods,
-- images (array of https URLs or {url, storage_path}; first = cover).
create or replace function public.upsert_listing(p_listing jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_id    uuid := private.try_uuid(p_listing ->> 'id');
  v_old   public.listings;
  v_type  public.listing_type;
  v_cat   uuid;
  v_terms uuid;
  v_img   jsonb;
  v_url   text;
  v_i     integer := 0;
begin
  if not private.is_owner() then perform private.fail('OWNER_ONLY', 'Only owner accounts can list items.'); end if;
  if jsonb_typeof(p_listing) is distinct from 'object' then perform private.fail('INVALID_INPUT', 'Listing data is missing.'); end if;

  if v_id is not null then
    select * into v_old from public.listings where id = v_id;
    if found and v_old.owner_id <> v_uid then perform private.fail('NOT_ALLOWED', 'This listing belongs to another owner.'); end if;
  end if;

  v_type := coalesce(nullif(p_listing ->> 'type', ''), v_old.type::text, 'physical')::public.listing_type;

  select c.id into v_cat from public.categories c
  where c.slug = coalesce(p_listing ->> 'category', p_listing ->> 'category_id')
     or c.id = private.try_uuid(p_listing ->> 'category_id')
  limit 1;
  v_cat := coalesce(v_cat, v_old.category_id);
  if v_cat is null then perform private.fail('INVALID_INPUT', 'Choose a category to continue.'); end if;

  select t.id into v_terms from public.booking_terms t
  where (t.id = private.try_uuid(p_listing ->> 'terms_id') and (t.owner_id is null or t.owner_id = v_uid))
     or (t.owner_id is null and t.slug = coalesce(nullif(p_listing ->> 'terms_id', ''),
                                                  case when v_type = 'service' then 't_service' else 't_rental' end))
  order by (t.owner_id is not null) desc
  limit 1;

  if v_old.id is null then
    insert into public.listings (id, owner_id, category_id, terms_id, type, title, description, condition, specifications,
                                 quantity_total, pricing_unit, base_price, deposit_amount, location_label, delivery_methods, status)
    values (coalesce(v_id, gen_random_uuid()), v_uid, v_cat, v_terms, v_type,
            left(btrim(coalesce(p_listing ->> 'title', '')), 120),
            left(btrim(coalesce(p_listing ->> 'description', '')), 5000),
            left(btrim(coalesce(p_listing ->> 'condition', '')), 60),
            coalesce(case when jsonb_typeof(p_listing -> 'specifications') = 'array' then p_listing -> 'specifications' end, '[]'::jsonb),
            greatest(coalesce((p_listing ->> 'quantity_total')::integer, 1), 1),
            coalesce(nullif(p_listing ->> 'pricing_unit', ''), case when v_type = 'service' then 'event' else 'day' end),
            greatest(coalesce((p_listing ->> 'base_price')::numeric, 0), 0),
            greatest(coalesce((p_listing ->> 'deposit_amount')::numeric, 0), 0),
            left(btrim(coalesce(p_listing ->> 'location_label', '')), 160),
            coalesce(array(select jsonb_array_elements_text(p_listing -> 'delivery_methods')), '{}'),
            'draft')
    returning id into v_id;
  else
    update public.listings set
      category_id      = v_cat,
      terms_id         = coalesce(v_terms, terms_id),
      type             = v_type,
      title            = coalesce(left(btrim(p_listing ->> 'title'), 120), title),
      description      = coalesce(left(btrim(p_listing ->> 'description'), 5000), description),
      condition        = coalesce(left(btrim(p_listing ->> 'condition'), 60), condition),
      specifications   = coalesce(case when jsonb_typeof(p_listing -> 'specifications') = 'array' then p_listing -> 'specifications' end, specifications),
      quantity_total   = greatest(coalesce((p_listing ->> 'quantity_total')::integer, quantity_total), 1),
      pricing_unit     = coalesce(nullif(p_listing ->> 'pricing_unit', ''), pricing_unit),
      base_price       = greatest(coalesce((p_listing ->> 'base_price')::numeric, base_price), 0),
      deposit_amount   = greatest(coalesce((p_listing ->> 'deposit_amount')::numeric, deposit_amount), 0),
      location_label   = coalesce(left(btrim(p_listing ->> 'location_label'), 160), location_label),
      delivery_methods = case when jsonb_typeof(p_listing -> 'delivery_methods') = 'array'
                              then array(select jsonb_array_elements_text(p_listing -> 'delivery_methods'))
                              else delivery_methods end
    where id = v_id;
  end if;

  if jsonb_typeof(p_listing -> 'images') = 'array' then
    delete from public.listing_images where listing_id = v_id;
    for v_img in select * from jsonb_array_elements(p_listing -> 'images') loop
      v_url := case when jsonb_typeof(v_img) = 'object' then v_img ->> 'url' else v_img #>> '{}' end;
      if v_url is null or v_url !~ '^https://' then
        perform private.fail('INVALID_INPUT', 'Upload photos first; listings store https image URLs only.');
      end if;
      insert into public.listing_images (listing_id, url, storage_path, sort_order, is_cover)
      values (v_id, v_url, case when jsonb_typeof(v_img) = 'object' then v_img ->> 'storage_path' end, v_i, v_i = 0);
      v_i := v_i + 1;
      exit when v_i >= 12;
    end loop;
  end if;

  return jsonb_build_object('listing_id', v_id, 'status', (select status from public.listings where id = v_id));
end;
$$;

-- Publish, pause, archive or return to draft. Publishing runs the publish gate.
create or replace function public.set_listing_status(p_listing_id uuid, p_status public.listing_status)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  l public.listings;
begin
  select * into l from public.listings where id = p_listing_id for update;
  if not found or l.owner_id <> (select auth.uid()) then
    perform private.fail('NOT_ALLOWED', 'Only the owner can change this listing.');
  end if;
  if not private.is_owner() then perform private.fail('OWNER_ONLY', 'Only active owner accounts can change listings.'); end if;
  if p_status = 'active' and l.status <> 'active' then
    perform private.assert_publishable(l);
  end if;
  update public.listings set status = p_status where id = p_listing_id;
  return jsonb_build_object('listing_id', p_listing_id, 'status', p_status);
end;
$$;

create or replace function public.duplicate_listing(p_listing_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  l      public.listings;
  v_new  uuid := gen_random_uuid();
begin
  select * into l from public.listings where id = p_listing_id;
  if not found or l.owner_id <> (select auth.uid()) or not private.is_owner() then
    perform private.fail('NOT_ALLOWED', 'Only the owner can duplicate this listing.');
  end if;
  insert into public.listings (id, owner_id, category_id, terms_id, type, title, description, condition, specifications,
                               quantity_total, pricing_unit, base_price, deposit_amount, delivery_fee, location_label,
                               delivery_methods, status)
  values (v_new, l.owner_id, l.category_id, l.terms_id, l.type, left(l.title || ' (copy)', 120), l.description, l.condition,
          l.specifications, l.quantity_total, l.pricing_unit, l.base_price, l.deposit_amount, l.delivery_fee,
          l.location_label, l.delivery_methods, 'draft');
  insert into public.listing_images (listing_id, url, storage_path, sort_order, is_cover, alt_text)
  select v_new, i.url, null, i.sort_order, i.is_cover, i.alt_text from public.listing_images i where i.listing_id = l.id;
  return jsonb_build_object('listing_id', v_new, 'status', 'draft');
end;
$$;

-- Owner availability management (Owner_AvailabilityCalendar "Block dates").
create or replace function public.block_listing_dates(
  p_listing_id uuid, p_start_date date, p_end_date date,
  p_available_quantity integer default 0, p_notes text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not exists (select 1 from public.listings l where l.id = p_listing_id and l.owner_id = (select auth.uid()))
     or not private.is_owner() then
    perform private.fail('NOT_ALLOWED', 'Only the owner can block dates on this listing.');
  end if;
  if p_start_date is null or p_end_date is null or p_end_date < p_start_date then
    perform private.fail('INVALID_DATES', 'Pick a start day and an end day on or after it.');
  end if;
  insert into public.listing_availability (listing_id, kind, start_date, end_date, available_quantity, notes, created_by)
  values (p_listing_id, 'blocked', p_start_date, p_end_date, greatest(coalesce(p_available_quantity, 0), 0),
          left(btrim(coalesce(p_notes, '')), 300), (select auth.uid()))
  returning id into v_id;
  return jsonb_build_object('block_id', v_id);
end;
$$;

create or replace function public.unblock_listing_dates(p_block_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.listing_availability a
  using public.listings l
  where a.id = p_block_id and l.id = a.listing_id and l.owner_id = (select auth.uid());
  if not found then perform private.fail('NOT_ALLOWED', 'Only the owner can remove this block.'); end if;
  return jsonb_build_object('block_id', p_block_id, 'removed', true);
end;
$$;

-- Identity / business verification. Files must already be in the caller's
-- folder of the PRIVATE identity-documents bucket. Contact verification comes
-- from Supabase Auth. p_contact_verified remains for existing app builds.
create or replace function public.submit_verification(
  p_document_type text, p_id_front_path text, p_id_back_path text, p_selfie_path text,
  p_business_doc_path text default null, p_contact_verified boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid  uuid := (select auth.uid());
  v_type public.account_type := private.current_account_type();
  v_path text;
  v_sim  boolean := false;
  v_contact_verified boolean := false;
  v_id   uuid;
begin
  if v_uid is null or v_type is null then
    perform private.fail('NOT_ALLOWED', 'Sign in with a renter or owner account first.');
  end if;
  if exists (select 1 from public.verification_requests where user_id = v_uid and status = 'pending') then
    perform private.fail('ALREADY_PENDING', 'Your verification is already in review.');
  end if;
  foreach v_path in array array_remove(array[p_id_front_path, p_id_back_path, p_selfie_path, p_business_doc_path], null) loop
    if split_part(v_path, '/', 1) <> v_uid::text then
      perform private.fail('INVALID_INPUT', 'Documents must be uploaded to your own identity-documents folder.');
    end if;
    if not exists (
      select 1 from storage.objects o where o.bucket_id = 'identity-documents' and o.name = v_path
    ) then
      perform private.fail('DOCUMENTS_REQUIRED', 'Upload each verification document before submitting.');
    end if;
  end loop;
  if p_id_front_path is null or p_id_back_path is null or p_selfie_path is null
     or (v_type = 'owner' and p_business_doc_path is null) then
    if private.current_environment() = 'production' then
      perform private.fail('DOCUMENTS_REQUIRED', 'Add the front and back of your ID, a selfie and, for owners, your business registration.');
    end if;
    v_sim := true;  -- allowed outside production for testing; flagged as simulated
  end if;
  select exists (
    select 1 from auth.users u where u.id = v_uid
      and nullif(u.phone, '') is not null and u.phone_confirmed_at is not null
  ) into v_contact_verified;

  insert into public.verification_requests (user_id, kind, document_type, id_front_path, id_back_path, selfie_path,
                                            business_doc_path, contact_verified, status, is_simulated)
  values (v_uid, case when v_type = 'owner' then 'business'::public.verification_kind else 'identity'::public.verification_kind end,
          left(coalesce(nullif(btrim(p_document_type), ''), 'National ID'), 60),
          p_id_front_path, p_id_back_path, p_selfie_path, p_business_doc_path, v_contact_verified,
          'pending', v_sim)
  returning id into v_id;
  update public.profiles set verification_status = 'pending' where id = v_uid;
  return jsonb_build_object('request_id', v_id, 'status', 'pending', 'is_simulated', v_sim);
end;
$$;

-- Staging/development only: the live equivalent of the app's Demo Controls
-- (approve / in review / reject your own verification). Refused in production.
create or replace function public.staging_set_verification(p_status public.verification_status)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if private.current_environment() = 'production' then
    perform private.fail('NOT_ALLOWED', 'Verification can only be simulated outside production.');
  end if;
  if v_uid is null or private.current_account_type() is null then
    perform private.fail('NOT_ALLOWED', 'Sign in with a renter or owner account first.');
  end if;
  update public.profiles set verification_status = p_status where id = v_uid;
  update public.verification_requests
     set status = case when p_status = 'unsubmitted' then 'rejected'::public.verification_status else p_status end,
         is_simulated = true, reviewed_at = case when p_status in ('approved', 'rejected') then now() end
   where id = (select v.id from public.verification_requests v where v.user_id = v_uid order by v.submitted_at desc limit 1);
  if p_status = 'approved' then
    update public.owner_profiles set business_verified_at = now() where user_id = v_uid;
  end if;
  return jsonb_build_object('verification_status', p_status, 'is_simulated', true);
end;
$$;

-- Payout settings in demo payment mode (masked data only, flagged simulated).
-- In live mode the payout-account-upsert Edge Function stores the encrypted number.
create or replace function public.upsert_payout_account(
  p_channel text, p_bank_name text, p_account_name text, p_account_last4 text, p_schedule text default 'weekly')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_id  uuid;
begin
  if not private.is_owner() then perform private.fail('OWNER_ONLY', 'Only owner accounts have payout settings.'); end if;
  if private.payment_mode() = 'live' then
    perform private.fail('USE_EDGE_FUNCTION', 'In live mode the payout-account-upsert Edge Function saves payout accounts.');
  end if;
  if coalesce(p_account_last4, '') !~ '^[0-9]{4}$' then
    perform private.fail('INVALID_INPUT', 'Enter the last 4 digits of the account.');
  end if;
  select a.id into v_id from public.owner_payout_accounts a where a.owner_id = v_uid and a.is_default;
  if v_id is null then
    insert into public.owner_payout_accounts (owner_id, channel, bank_name, account_name, account_last4, schedule, is_default, is_simulated)
    values (v_uid, coalesce(nullif(p_channel, ''), 'bank'), btrim(p_bank_name), btrim(p_account_name), p_account_last4,
            coalesce(nullif(p_schedule, ''), 'weekly'), true, true)
    returning id into v_id;
  else
    update public.owner_payout_accounts
       set channel = coalesce(nullif(p_channel, ''), 'bank'), bank_name = btrim(p_bank_name), account_name = btrim(p_account_name),
           account_last4 = p_account_last4, schedule = coalesce(nullif(p_schedule, ''), 'weekly'), is_simulated = true
     where id = v_id;
  end if;
  return jsonb_build_object('payout_account_id', v_id, 'is_simulated', true);
end;
$$;

-- "Save this method" on the payment page, demo payment mode only (display label).
create or replace function public.register_payment_method(p_method text, p_display_label text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid  uuid := (select auth.uid());
  v_type text := private.normalize_method(p_method);
  v_id   uuid;
begin
  if v_uid is null or not private.is_active_user() then perform private.fail('AUTH_REQUIRED', 'Sign in first.'); end if;
  if private.payment_mode() = 'live' then
    perform private.fail('USE_EDGE_FUNCTION', 'In live mode saved methods are recorded by the payment provider flow.');
  end if;
  insert into public.payment_methods (user_id, provider, method_type, display_label, is_simulated)
  values (v_uid, 'demo', v_type, left(coalesce(nullif(btrim(p_display_label), ''), p_method), 60), true)
  on conflict (user_id, provider, method_type) do update set display_label = excluded.display_label
  returning id into v_id;
  return jsonb_build_object('payment_method_id', v_id, 'method_type', v_type);
end;
$$;

-- =============================================================================
-- E. Service-role RPCs (Edge Functions only; never callable by app users)
-- =============================================================================

create or replace function public.create_booking_hold_for(
  p_renter_id uuid, p_listing_id uuid, p_start_at timestamptz, p_end_at timestamptz,
  p_quantity integer, p_fulfillment text, p_notes text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  b public.bookings;
begin
  b := private.create_booking_hold(p_renter_id, p_listing_id, p_start_at, p_end_at, p_quantity, p_fulfillment, p_notes, false);
  return to_jsonb(b);
end;
$$;

create or replace function public.confirm_booking_payment(p_transaction_id uuid, p_provider_payment_ref text default null)
returns jsonb
language sql
security definer
set search_path = ''
as $$ select private.confirm_payment_internal(p_transaction_id, p_provider_payment_ref) $$;

create or replace function public.fail_booking_payment(
  p_transaction_id uuid, p_status public.payment_status, p_failure_code text default null, p_failure_message text default null)
returns jsonb
language sql
security definer
set search_path = ''
as $$ select private.fail_payment_internal(p_transaction_id, p_status, p_failure_code, p_failure_message) $$;

-- Stores a provider event once. duplicate = true for replays; processed tells
-- the webhook whether an earlier delivery already finished (retry otherwise).
create or replace function public.record_webhook_event(
  p_provider text, p_event_id text, p_event_type text, p_signature_valid boolean,
  p_payload jsonb default '{}'::jsonb, p_transaction_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id        uuid;
  v_processed boolean;
begin
  insert into private.payment_webhook_events (provider, event_id, event_type, signature_valid, payload, transaction_id)
  values (p_provider, p_event_id, left(coalesce(p_event_type, 'unknown'), 120), p_signature_valid, coalesce(p_payload, '{}'::jsonb), p_transaction_id)
  on conflict (provider, event_id) do nothing
  returning id into v_id;
  if v_id is null then
    select e.id, e.processed_at is not null into v_id, v_processed
    from private.payment_webhook_events e where e.provider = p_provider and e.event_id = p_event_id;
    return jsonb_build_object('id', v_id, 'duplicate', true, 'processed', v_processed);
  end if;
  return jsonb_build_object('id', v_id, 'duplicate', false, 'processed', false);
end;
$$;

-- Success marks the event processed. An error is recorded but the event stays
-- unprocessed, so a provider retry is handled again (all handlers are idempotent).
create or replace function public.mark_webhook_event_processed(p_event_row_id uuid, p_error text default null)
returns void
language sql
security definer
set search_path = ''
as $$
  update private.payment_webhook_events
     set processed_at = case when p_error is null then now() end,
         processing_error = left(p_error, 1000)
   where id = p_event_row_id
$$;

-- Account deletion (App Store requirement), step 1 of 2. Called by the
-- account-delete Edge Function, which then deletes or anonymizes the auth user.
-- Refuses while bookings are open. Financial history is kept, anonymized.
create or replace function public.prepare_account_deletion(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  p          public.profiles;
  v_open     integer;
  v_history  boolean;
begin
  select * into p from public.profiles where id = p_user_id for update;
  if not found then
    return jsonb_build_object('hard_delete', true, 'kept_records', false);
  end if;
  if exists (select 1 from public.platform_admins a where a.user_id = p_user_id and a.is_active and a.revoked_at is null) then
    perform private.fail('ADMIN_ACCOUNT', 'Revoke the admin role before deleting this account.');
  end if;
  select count(*) into v_open from public.bookings b
  where (b.renter_id = p_user_id or b.owner_id = p_user_id)
    and private.booking_holds_stock(b.status, b.hold_expires_at);
  if v_open > 0 then
    perform private.fail('ACTIVE_BOOKINGS', format('Finish or cancel your %s open booking(s) before deleting your account.', v_open));
  end if;

  -- Owner content: drop listings that were never booked, archive the rest.
  delete from public.listings l
   where l.owner_id = p_user_id and not exists (select 1 from public.bookings b where b.listing_id = l.id);
  update public.listings set status = 'archived' where owner_id = p_user_id and status <> 'archived';
  update public.owner_storefronts
     set store_name = 'Closed store', description = '', logo_url = null, cover_url = null,
         service_area = '', is_published = false
   where owner_id = p_user_id;

  -- Personal data.
  delete from public.saved_listings where user_id = p_user_id;
  delete from public.payment_methods where user_id = p_user_id;
  delete from public.notifications where user_id = p_user_id;
  delete from private.payout_account_secrets s
   using public.owner_payout_accounts a
   where s.payout_account_id = a.id and a.owner_id = p_user_id;
  delete from public.owner_payout_accounts a
   where a.owner_id = p_user_id and not exists (select 1 from public.owner_payouts o where o.payout_account_id = a.id);
  update public.owner_payout_accounts set account_name = 'Deleted user', is_default = false where owner_id = p_user_id;
  update public.renter_profiles
     set email = null, phone = null, phone_verified_at = null, city = '', delivery_address = ''
   where user_id = p_user_id;
  update public.owner_profiles
     set email = null, phone = null, phone_verified_at = null, legal_name = '', registration_number = null, business_address = ''
   where user_id = p_user_id;
  update public.verification_requests
     set id_front_path = null, id_back_path = null, selfie_path = null, business_doc_path = null
   where user_id = p_user_id;
  update public.profiles
     set display_name = 'Deleted user', avatar_url = null, account_status = 'deactivated'
   where id = p_user_id;

  v_history := exists (select 1 from public.bookings b where b.renter_id = p_user_id or b.owner_id = p_user_id)
            or exists (select 1 from public.listings l where l.owner_id = p_user_id)
            or exists (select 1 from public.listing_reviews r where r.author_id = p_user_id)
            or exists (select 1 from public.disputes d where d.reporter_id = p_user_id)
            or exists (select 1 from public.owner_payouts o where o.owner_id = p_user_id);
  return jsonb_build_object('hard_delete', not v_history, 'kept_records', v_history);
end;
$$;

create or replace function public.record_refund_result(
  p_refund_id uuid, p_status public.refund_status, p_provider_refund_ref text default null, p_message text default null)
returns void
language sql
security definer
set search_path = ''
as $$ select private.complete_refund(p_refund_id, p_status, p_provider_refund_ref, p_message) $$;

create or replace function public.save_payout_account_secure(
  p_owner_id uuid, p_channel text, p_bank_name text, p_account_name text, p_account_last4 text,
  p_schedule text, p_ciphertext text, p_key_version integer default 1)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not exists (select 1 from public.owner_profiles where user_id = p_owner_id) then
    perform private.fail('OWNER_ONLY', 'Payout accounts belong to owner accounts.');
  end if;
  select a.id into v_id from public.owner_payout_accounts a where a.owner_id = p_owner_id and a.is_default;
  if v_id is null then
    insert into public.owner_payout_accounts (owner_id, channel, bank_name, account_name, account_last4, schedule, is_default, is_simulated)
    values (p_owner_id, p_channel, btrim(p_bank_name), btrim(p_account_name), p_account_last4, coalesce(p_schedule, 'weekly'), true, false)
    returning id into v_id;
  else
    update public.owner_payout_accounts
       set channel = p_channel, bank_name = btrim(p_bank_name), account_name = btrim(p_account_name),
           account_last4 = p_account_last4, schedule = coalesce(p_schedule, 'weekly'), is_simulated = false, verified_at = null
     where id = v_id;
  end if;
  insert into private.payout_account_secrets (payout_account_id, account_number_ciphertext, key_version)
  values (v_id, p_ciphertext, coalesce(p_key_version, 1))
  on conflict (payout_account_id) do update
    set account_number_ciphertext = excluded.account_number_ciphertext, key_version = excluded.key_version, created_at = now();
  return jsonb_build_object('payout_account_id', v_id);
end;
$$;

create or replace function public.record_payment_method_for(
  p_user_id uuid, p_provider text, p_method_type text, p_display_label text,
  p_customer_ref text default null, p_method_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  insert into public.payment_methods (user_id, provider, method_type, display_label, provider_customer_ref, provider_method_ref, is_simulated)
  values (p_user_id, p_provider, private.normalize_method(p_method_type), left(p_display_label, 60), p_customer_ref, p_method_ref, false)
  on conflict (user_id, provider, method_type) do update
    set display_label = excluded.display_label, provider_customer_ref = excluded.provider_customer_ref,
        provider_method_ref = excluded.provider_method_ref
  returning id into v_id;
  return jsonb_build_object('payment_method_id', v_id);
end;
$$;

-- =============================================================================
-- F. Maintenance
-- =============================================================================

-- Expired holds stop reserving stock at their deadline. This optional cleanup
-- also updates their stored status so the app displays "Expired".
create or replace function private.expire_booking_holds()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  perform private.set_actor('system', 'Checkout hold expired');
  with expired as (
    update public.bookings
       set status = 'expired', payment_status = case when payment_status = 'pending' then 'unpaid'::public.booking_payment_status else payment_status end,
           hold_expires_at = null
     where status = 'pendingPayment' and hold_expires_at < now()
    returning id),
  tx as (
    update public.payment_transactions t
       set status = 'expired'
      from expired e
     where t.booking_id = e.id and t.status in ('pending', 'processing')
    returning t.id)
  select count(*) into v_count from expired;
  return v_count;
end;
$$;

create or replace function private.release_available_earnings()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  update public.owner_earnings e
     set status = 'available'
   where e.status = 'pending'
     and e.available_at <= now()
     and not exists (select 1 from public.disputes d
                     where d.booking_id = e.booking_id and d.status in ('open', 'under_review'));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Readiness report for going live (SQL Editor or an admin with settings.update).
create or replace function public.go_live_check()
returns table (check_name text, ok boolean, detail text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_admin('settings.update');
  return query
  select 'environment is production', private.current_environment() = 'production',
         'Current: ' || private.current_environment()
  union all
  select 'payment_mode is live', private.payment_mode() = 'live',
         'Current: ' || private.payment_mode() || '. Live also needs PAYMENT_PROVIDER and provider keys as Edge Function secrets.'
  union all
  select 'no demo accounts', not exists (select 1 from public.profiles where is_demo),
         (select count(*)::text from public.profiles where is_demo) || ' demo profiles. Run: select public.demo_purge();'
  union all
  select 'a super admin exists', exists (select 1 from public.platform_admins where role = 'super_admin' and is_active and revoked_at is null),
         'Run: select public.provision_first_master_admin(''you@company.com'');'
  union all
  select 'RLS enabled on every public table',
         not exists (select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity),
         'Tables without RLS: ' || coalesce((select string_agg(c.relname, ', ') from pg_catalog.pg_class c
                     join pg_catalog.pg_namespace n on n.oid = c.relnamespace
                     where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity), 'none')
  union all
  select 'private buckets are private',
         not exists (select 1 from storage.buckets where id in ('identity-documents', 'booking-evidence') and public),
         'identity-documents and booking-evidence must not be public'
  union all
  select 'no unfinished simulated checkouts',
         not exists (select 1 from public.payment_transactions where is_simulated and status in ('pending', 'processing')),
         'Simulated transactions still pending';
end;
$$;

-- =============================================================================
-- G. Function privileges
-- =============================================================================
do $$
declare
  r record;
  v_public_read text[] := array['search_listings', 'get_listing_availability', 'check_listing_availability'];
  v_app text[] := array[
    'get_my_account', 'start_checkout', 'transition_booking', 'confirm_handover', 'request_return',
    'complete_return_inspection', 'complete_service', 'leave_review', 'respond_review', 'create_dispute',
    'respond_dispute', 'close_dispute', 'open_conversation', 'send_message', 'mark_conversation_read',
    'mark_notifications_read', 'toggle_saved_listing', 'upsert_listing', 'set_listing_status',
    'duplicate_listing', 'block_listing_dates', 'unblock_listing_dates', 'submit_verification',
    'staging_set_verification', 'upsert_payout_account', 'register_payment_method', 'owner_dashboard_stats',
    'admin_whoami', 'admin_set_account_status', 'admin_review_verification', 'admin_moderate_listing',
    'admin_moderate_storefront', 'admin_moderate_review', 'admin_override_booking_status', 'admin_resolve_dispute',
    'admin_issue_refund', 'admin_record_payout', 'admin_update_setting', 'admin_grant_role', 'admin_revoke_role',
    'admin_platform_metrics', 'admin_list_webhook_events', 'go_live_check'];
  v_service text[] := array[
    'create_booking_hold_for', 'confirm_booking_payment', 'fail_booking_payment', 'record_webhook_event',
    'mark_webhook_event_processed', 'record_refund_result', 'save_payout_account_secure', 'record_payment_method_for',
    'prepare_account_deletion'];
  v_owner_only text[] := array['provision_first_master_admin', 'demo_purge'];
begin
  -- public schema: explicit allow-lists
  for r in
    select p.oid::regprocedure as sig, p.proname
    from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = any (v_public_read || v_app || v_service || v_owner_only)
  loop
    execute format('revoke all on function %s from public, anon, authenticated, service_role', r.sig);
    if r.proname = any (v_public_read) then
      execute format('grant execute on function %s to anon, authenticated, service_role', r.sig);
    elsif r.proname = any (v_app) then
      execute format('grant execute on function %s to authenticated, service_role', r.sig);
    elsif r.proname = any (v_service) then
      execute format('grant execute on function %s to service_role', r.sig);
    end if;  -- owner-only: no API role at all (SQL Editor runs as the owner)
  end loop;

  -- private schema: unreachable through the API; executable so RLS policies and
  -- SECURITY INVOKER guard triggers can use the helpers.
  for r in
    select p.oid::regprocedure as sig
    from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'private'
  loop
    execute format('revoke all on function %s from public', r.sig);
    execute format('grant execute on function %s to anon, authenticated, service_role', r.sig);
  end loop;
end
$$;

-- #############################################################################
-- 14_app_contract.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 14 · App contract (read model for the FlutterFlow app)
-- -----------------------------------------------------------------------------
-- public.app_bootstrap() returns everything the caller may see, already shaped
-- like the app's App State (camelCase keys, the app's own ids):
--   booking id        = reference_code (OVR-xxxx)
--   conversation id   = conversation_key (c_<renter>_<listing>)
--   category id       = slug
--   booking terms id  = slug for platform terms, uuid for an owner's own terms
--   store id          = the owner's user id
--
-- SECURITY INVOKER: it runs as the caller, so every grant and RLS policy from
-- file 10 still applies. It can never return more than the tables allow.
-- Visitors (not signed in) get the public catalog only.
--
-- Calendar fields (booking and slot start/end) are sent as platform wall time
-- without an offset (the `timezone` setting), so a booking shows on the same
-- calendar day on every device. Event times (createdAt, sentAt, …) are ISO
-- timestamps with an offset.
--
-- Also adds the realtime publication used for live chat, notifications and
-- booking updates. Safe to run again.
-- =============================================================================

create or replace function public.app_bootstrap(p_listing_limit integer default 300)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_uid      uuid := (select auth.uid());
  v_tz       text := 'Asia/Manila';
  v_limit    integer := least(greatest(coalesce(p_listing_limit, 300), 1), 1000);
  v_wall     text := 'YYYY-MM-DD"T"HH24:MI:SS';
  v_listings uuid[];
  v_people   uuid[];
  v_role     text;
  v_email    text;
  v_phone    text;
  v_out      jsonb;
begin
  select coalesce(s.value #>> '{}', 'Asia/Manila') into v_tz
    from public.platform_settings s where s.key = 'timezone';
  v_tz := coalesce(v_tz, 'Asia/Manila');

  -- Listings in scope: the newest active catalog, plus (signed in) my own,
  -- the ones I booked, chatted about or saved. RLS removes anything else.
  select coalesce(array_agg(x.id), '{}') into v_listings
    from (select l.id from public.listings l
           where l.status = 'active' and l.moderation_status = 'approved'
           order by l.published_at desc nulls last, l.created_at desc
           limit v_limit) x;

  if v_uid is not null then
    select coalesce(array_agg(distinct y.id), '{}') into v_listings
      from (select unnest(v_listings) as id
            union select l.id from public.listings l where l.owner_id = v_uid
            union select b.listing_id from public.bookings b where b.renter_id = v_uid or b.owner_id = v_uid
            union select c.listing_id from public.conversations c where c.renter_id = v_uid or c.owner_id = v_uid
            union select s.listing_id from public.saved_listings s where s.user_id = v_uid) y;
  end if;

  -- People in scope: listing owners and review authors (+ my counterparts).
  select coalesce(array_agg(distinct z.id), '{}') into v_people
    from (select l.owner_id as id from public.listings l where l.id = any (v_listings)
          union select r.author_id from public.listing_reviews r where r.listing_id = any (v_listings)) z;

  if v_uid is not null then
    select coalesce(array_agg(distinct z.id), '{}') into v_people
      from (select unnest(v_people) as id
            union select v_uid
            union select b.renter_id from public.bookings b where b.owner_id = v_uid
            union select b.owner_id from public.bookings b where b.renter_id = v_uid
            union select c.renter_id from public.conversations c where c.owner_id = v_uid
            union select c.owner_id from public.conversations c where c.renter_id = v_uid) z;

    select p.account_type::text into v_role from public.profiles p where p.id = v_uid;
    select coalesce(r.email, o.email), coalesce(r.phone, o.phone) into v_email, v_phone
      from (select 1) one
      left join public.renter_profiles r on r.user_id = v_uid
      left join public.owner_profiles  o on o.user_id = v_uid;
  end if;

  v_out := jsonb_build_object(
    'apiVersion', 1,
    'serverTime', now(),
    'settings', (
      select coalesce(jsonb_object_agg(s.key, s.value), '{}'::jsonb)
             || jsonb_build_object('utcOffsetMinutes',
                  round(extract(epoch from ((now() at time zone v_tz) - (now() at time zone 'UTC'))) / 60)::int)
        from public.platform_settings s where s.is_public),

    'categories', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', c.slug, 'name', c.name, 'iconName', coalesce(c.icon_name, ''),
               'kind', c.kind::text, 'parentId', coalesce(pc.slug, ''),
               'imageUrl', coalesce(c.image_url, ''), 'tagline', coalesce(c.tagline, ''))
             order by c.sort_order, c.name), '[]'::jsonb)
        from public.categories c
        left join public.categories pc on pc.id = c.parent_id
       where c.is_active),

    'bookingTerms', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', case when t.owner_id is null then t.slug else t.id::text end,
               'pricingUnit', coalesce(t.pricing_unit, ''),
               'minimumDuration', coalesce(t.minimum_duration, 1),
               'depositPolicy', coalesce(t.deposit_policy, ''),
               'cancellationPolicy', coalesce(t.cancellation_policy, ''),
               'latePolicy', coalesce(t.late_policy, ''),
               'damagePolicy', coalesce(t.damage_policy, ''),
               'handoverInstructions', coalesce(t.handover_instructions, ''),
               'servicePolicy', coalesce(t.service_policy, ''))), '[]'::jsonb)
        from public.booking_terms t
       where t.owner_id is null
          or (v_uid is not null and t.owner_id = v_uid)
          or t.id in (select l.terms_id from public.listings l where l.id = any (v_listings))),

    'listings', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', l.id::text,
               'ownerId', l.owner_id::text,
               'type', l.type::text,
               'categoryId', coalesce(c.slug, ''),
               'title', l.title,
               'description', coalesce(l.description, ''),
               'coverUrl', coalesce(img.cover, ''),
               'imageUrls', coalesce(img.urls, '[]'::jsonb),
               'specifications', coalesce(l.specifications, '[]'::jsonb),
               'condition', coalesce(l.condition, ''),
               'quantityTotal', l.quantity_total,
               'unit', l.pricing_unit,
               'basePrice', l.base_price,
               'depositAmount', l.deposit_amount,
               'locationLabel', coalesce(l.location_label, ''),
               'deliveryMethods', to_jsonb(coalesce(l.delivery_methods, '{}'::text[])),
               'status', l.status::text,
               'termsId', coalesce(case when t.owner_id is null then t.slug else t.id::text end, ''),
               'ratingAverage', l.rating_average,
               'reviewCount', l.review_count)
             order by l.published_at desc nulls last, l.created_at desc), '[]'::jsonb)
        from public.listings l
        left join public.categories c on c.id = l.category_id
        left join public.booking_terms t on t.id = l.terms_id
        left join lateral (
               select jsonb_agg(i.url order by i.is_cover desc, i.sort_order, i.created_at) as urls,
                      (array_agg(i.url order by i.is_cover desc, i.sort_order, i.created_at))[1] as cover
                 from public.listing_images i where i.listing_id = l.id) img on true
       where l.id = any (v_listings)),

    'availabilitySlots', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', a.id::text,
               'listingId', a.listing_id::text,
               'startAt', to_char(coalesce(a.start_at at time zone v_tz, a.start_date::timestamp), v_wall),
               'endAt', to_char(coalesce(a.end_at at time zone v_tz, a.end_date::timestamp), v_wall),
               'availableQuantity', coalesce(a.available_quantity, 0),
               'isBlocked', a.kind = 'blocked',
               'notes', coalesce(a.notes, ''))
             order by a.start_date, a.start_at), '[]'::jsonb)
        from public.listing_availability a
       where a.listing_id = any (v_listings)
         and a.end_date >= (now() at time zone v_tz)::date - 1),

    'ownerProfiles', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', s.owner_id::text,
               'userId', s.owner_id::text,
               'storeName', s.store_name,
               'description', coalesce(s.description, ''),
               'coverUrl', coalesce(s.cover_url, ''),
               'logoUrl', coalesce(s.logo_url, ''),
               'businessType', coalesce(s.business_type_label, ''),
               'serviceArea', coalesce(s.service_area, ''),
               'verificationStatus', p.verification_status::text,
               'ratingAverage', s.rating_average)), '[]'::jsonb)
        from public.owner_storefronts s
        join public.profiles p on p.id = s.owner_id
       where s.owner_id = any (v_people)),

    'users', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', p.id::text,
               'role', p.account_type::text,
               'displayName', p.display_name,
               'email', case when p.id = v_uid then coalesce(v_email, '') else '' end,
               'phoneMasked', case
                   when p.id is distinct from v_uid or coalesce(v_phone, '') = '' then ''
                   when v_phone like '+63%' and char_length(v_phone) >= 8
                     then '+63 ' || substr(v_phone, 4, 1) || '•• ••• ' || right(v_phone, 4)
                   else '•••• ' || right(v_phone, 4) end,
               'avatarUrl', coalesce(p.avatar_url, ''),
               'verificationStatus', p.verification_status::text,
               'createdAt', p.created_at)), '[]'::jsonb)
        from public.profiles p
       where p.id = any (v_people)),

    'favoritePairs', '[]'::jsonb,
    'me', null);

  if v_uid is null then
    -- Visitors: visible reviews without booking references.
    v_out := v_out || jsonb_build_object('reviews', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', r.id::text, 'bookingId', '', 'listingId', r.listing_id::text,
               'authorId', r.author_id::text, 'stars', r.stars, 'comment', coalesce(r.comment, ''),
               'createdAt', r.created_at) order by r.created_at desc), '[]'::jsonb)
        from public.listing_reviews r
       where r.listing_id = any (v_listings)));
    return v_out;
  end if;

  v_out := v_out || jsonb_build_object(
    'me', jsonb_build_object(
      'id', v_uid::text,
      'role', coalesce(v_role, ''),
      'email', coalesce(v_email, ''),
      'accountStatus', (select p.account_status::text from public.profiles p where p.id = v_uid),
      'isDemo', coalesce((select p.is_demo from public.profiles p where p.id = v_uid), false)),

    'reviews', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', r.id::text, 'bookingId', coalesce(b.reference_code, ''),
               'listingId', r.listing_id::text, 'authorId', r.author_id::text, 'stars', r.stars,
               'comment', coalesce(r.comment, ''), 'createdAt', r.created_at)
             order by r.created_at desc), '[]'::jsonb)
        from public.listing_reviews r
        left join public.bookings b on b.id = r.booking_id
       where r.listing_id = any (v_listings) or r.author_id = v_uid or r.owner_id = v_uid),

    'bookings', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', b.reference_code,
               'listingId', b.listing_id::text,
               'ownerId', b.owner_id::text,
               'renterId', b.renter_id::text,
               'listingType', b.listing_type::text,
               'startAt', to_char(b.start_at at time zone v_tz, v_wall),
               'endAt', to_char(b.end_at at time zone v_tz, v_wall),
               'quantity', b.quantity,
               'fulfillment', coalesce(b.fulfillment, ''),
               'status', b.status::text,
               'subtotal', b.subtotal,
               -- The renter sees the fee they pay; the owner sees the commission deducted.
               'platformFee', case when b.owner_id = v_uid then b.owner_commission else b.renter_fee end,
               'deliveryFee', b.delivery_fee,
               'deposit', b.deposit,
               'discount', b.discount,
               'totalDue', b.total_due,
               'termsSnapshot', coalesce(b.terms_snapshot, ''),
               'notes', coalesce(b.notes, ''),
               'createdAt', b.created_at,
               'paymentStatus', b.payment_status::text,
               'holdExpiresAt', b.hold_expires_at,
               'isSimulated', b.is_simulated)
             order by b.created_at desc), '[]'::jsonb)
        from public.bookings b
       where b.renter_id = v_uid
          or (b.owner_id = v_uid and b.status <> 'pendingPayment'
              and not (b.status = 'expired' and b.payment_status = 'unpaid'))),

    'paymentRecords', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', t.id::text,
               'bookingId', b.reference_code,
               'type', 'booking',
               'methodLabel', case t.method_type
                   when 'gcash' then 'GCash' when 'maya' then 'Maya'
                   when 'card' then 'Credit or debit card' when 'online_banking' then 'Online banking'
                   when 'qrph' then 'QR Ph' when 'grab_pay' then 'GrabPay' else 'Other' end,
               'amount', t.amount,
               'status', case
                   when t.is_simulated and t.status = 'succeeded' then 'simulated_paid'
                   when t.is_simulated and t.status in ('refunded', 'partially_refunded') then 'simulated_refunded'
                   when t.is_simulated and t.status in ('pending', 'processing') then 'simulated_pending'
                   when t.status = 'succeeded' then 'paid'
                   else t.status::text end,
               'createdAt', t.created_at,
               'isSimulation', t.is_simulated)
             order by t.created_at desc), '[]'::jsonb)
        from public.payment_transactions t
        join public.bookings b on b.id = t.booking_id
       where t.payer_id = v_uid or (t.owner_id = v_uid and t.status <> 'pending')),

    'depositRecords', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', 'dep_' || b.reference_code,
               'bookingId', b.reference_code,
               'amount', d.amount,
               'deduction', d.deduction,
               'refundAmount', d.refund_amount,
               'status', case
                   when d.is_simulated and d.status in ('released', 'partially_released', 'refunded') then 'simulated_refunded'
                   else d.status::text end,
               'reason', coalesce(d.reason, ''))
             order by d.created_at desc), '[]'::jsonb)
        from public.booking_deposits d
        join public.bookings b on b.id = d.booking_id
       where b.renter_id = v_uid or b.owner_id = v_uid),

    'disputes', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', d.id::text,
               'bookingId', b.reference_code,
               'reporterId', d.reporter_id::text,
               'type', d.type,
               'description', d.description,
               'status', d.status::text,
               'createdAt', d.created_at)
             order by d.created_at desc), '[]'::jsonb)
        from public.disputes d
        join public.bookings b on b.id = d.booking_id
       where b.renter_id = v_uid or b.owner_id = v_uid),

    'conversations', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', c.conversation_key,
               'renterId', c.renter_id::text,
               'ownerId', c.owner_id::text,
               'listingId', c.listing_id::text,
               'bookingId', coalesce(b.reference_code, ''),
               'lastMessageAt', c.last_message_at)
             order by c.last_message_at desc), '[]'::jsonb)
        from public.conversations c
        left join public.bookings b on b.id = c.booking_id
       where c.renter_id = v_uid or c.owner_id = v_uid),

    -- The newest 1,000 messages across my conversations. A message counts as
    -- read once the other participant's last_read_at has passed it.
    'messages', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', m.id::text,
               'conversationId', m.conversation_key,
               'senderId', coalesce(m.sender_id::text, ''),
               'body', m.body,
               'sentAt', m.created_at,
               'isRead', exists (
                   select 1 from public.conversation_participants cp
                    where cp.conversation_id = m.conversation_id
                      and cp.last_read_at >= m.created_at
                      and (case when m.sender_id is null then cp.user_id = v_uid
                                else cp.user_id <> m.sender_id end)),
               'clientMessageId', coalesce(m.client_message_id, ''))
             order by m.created_at), '[]'::jsonb)
        from (select msg.id, msg.conversation_id, msg.sender_id, msg.body, msg.created_at,
                     msg.client_message_id, c.conversation_key
                from public.messages msg
                join public.conversations c on c.id = msg.conversation_id
               where c.renter_id = v_uid or c.owner_id = v_uid
               order by msg.created_at desc
               limit 1000) m),

    'notifications', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', n.id::text,
               'userId', n.user_id::text,
               'title', n.title,
               'body', coalesce(n.body, ''),
               'targetType', coalesce(n.target_type, ''),
               'targetId', coalesce(n.target_id, ''),
               'isRead', n.is_read,
               'createdAt', n.created_at)
             order by n.created_at desc), '[]'::jsonb)
        from (select * from public.notifications x
               where x.user_id = v_uid
               order by x.created_at desc
               limit 200) n),

    'favoritePairs', (
      select coalesce(jsonb_agg(v_uid::text || '|' || s.listing_id::text order by s.created_at), '[]'::jsonb)
        from public.saved_listings s where s.user_id = v_uid),

    'linkedMethods', (
      select coalesce(jsonb_agg(distinct case m.method_type
                 when 'gcash' then 'GCash' when 'maya' then 'Maya'
                 when 'card' then 'Credit or debit card' when 'online_banking' then 'Online banking'
                 else m.display_label end), '[]'::jsonb)
        from public.payment_methods m where m.user_id = v_uid));
  -- Payout accounts, schedule and history: owner_payout_overview() (16_payouts_v2.sql).

  return v_out;
end
$$;

comment on function public.app_bootstrap(integer) is
  'Everything the caller may see, shaped like the FlutterFlow App State. SECURITY INVOKER: RLS applies.';

revoke all on function public.app_bootstrap(integer) from public;
grant execute on function public.app_bootstrap(integer) to anon, authenticated, service_role;

-- Realtime: the app listens for its own notifications, messages and booking
-- updates, then refreshes. Realtime checks RLS for every subscriber.
do $$
declare
  t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['notifications', 'messages', 'bookings'] loop
      if not exists (select 1 from pg_publication_tables
                      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
        execute format('alter publication supabase_realtime add table public.%I', t);
      end if;
    end loop;
  end if;
end
$$;

-- #############################################################################
-- 16_payouts_v2.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 16 · Payouts v2 (creator feedback, round 1)
-- -----------------------------------------------------------------------------
-- What owners get:
--   * Payout accounts: one primary plus up to two backups (bank, GCash or Maya).
--     Add, edit, make primary, remove (a backup only).
--   * Optional schedule preference: 'manual' (default), 'weekly' (Mondays)
--     or 'monthly' (the 1st). A deployment must provide its own scheduler
--     to process weekly and monthly cash-outs.
--   * Cash out now: everything ready is paid to the primary account at once.
--     With payment_mode = 'demo' the payout is simulated and marked paid; with
--     'live' it is recorded as 'processing' for your payout provider or finance
--     team to send.
--   * Earnings are ready to cash out as soon as a booking completes
--     (payout_hold_days = 0). Raise it in platform_settings to hold money longer.
--     Earnings tied to an open dispute are never paid out.
--
-- Run after 01–12 and 14. Files 13 and 15 are optional staging data.
-- =============================================================================

-- Schedule ---------------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'owner_profiles' and column_name = 'payout_schedule') then
    alter table public.owner_profiles add column payout_schedule text not null default 'manual';
    -- Owners who already chose weekly or monthly keep it.
    update public.owner_profiles p set payout_schedule = a.schedule
      from public.owner_payout_accounts a
     where a.owner_id = p.user_id and a.is_default and a.schedule in ('weekly', 'monthly');
  end if;
end
$$;

alter table public.owner_profiles drop constraint if exists owner_profiles_payout_schedule_check;
alter table public.owner_profiles add constraint owner_profiles_payout_schedule_check
  check (payout_schedule in ('manual', 'weekly', 'monthly'));
comment on column public.owner_profiles.payout_schedule is
  'manual = the owner cashes out when they want; weekly = every Monday; monthly = on the 1st.';

-- The account keeps a copy for older clients that read it.
alter table public.owner_payout_accounts drop constraint if exists owner_payout_accounts_schedule_check;
alter table public.owner_payout_accounts add constraint owner_payout_accounts_schedule_check
  check (schedule in ('manual', 'weekly', 'monthly'));

-- How each payout was started.
alter table public.owner_payouts add column if not exists kind text not null default 'scheduled';
alter table public.owner_payouts drop constraint if exists owner_payouts_kind_check;
alter table public.owner_payouts add constraint owner_payouts_kind_check
  check (kind in ('instant', 'weekly', 'monthly', 'scheduled', 'admin'));

-- The payout method used, kept with the payout so the history stays right
-- after an account is edited or removed (masked data only).
alter table public.owner_payouts add column if not exists account_label text;
alter table public.owner_payouts add column if not exists account_name text;
alter table public.owner_payouts add column if not exists channel text;
comment on column public.owner_payouts.account_label is 'Payout method at the time, e.g. "BDO Unibank •••• 7890".';

-- Ready right after completion.
update public.platform_settings set value = '0'::jsonb, updated_at = now()
 where key = 'payout_hold_days' and value <> '0'::jsonb;

-- Helpers ----------------------------------------------------------------------------------
create or replace function private.payout_account_label(p_account public.owner_payout_accounts)
returns text language sql immutable set search_path = ''
as $$ select coalesce(p_account.bank_name || ' •••• ' || p_account.account_last4, 'Payout account') $$;

-- Earlier payouts get the method of the account they were sent to.
update public.owner_payouts p
   set account_label = coalesce(p.account_label, private.payout_account_label(a)),
       account_name = coalesce(p.account_name, a.account_name),
       channel = coalesce(p.channel, a.channel)
  from public.owner_payout_accounts a
 where a.id = p.payout_account_id
   and (p.account_label is null or p.account_name is null or p.channel is null);

-- Short reference shown on receipts, e.g. PO-1A2B3C4D.
create or replace function private.payout_reference(p_id uuid)
returns text language sql immutable set search_path = ''
as $$ select 'PO-' || upper(left(replace(p_id::text, '-', ''), 8)) $$;

-- Earnings an owner can cash out now (and the ones still on hold).
create or replace function private.owner_payout_amounts(p_owner uuid, out ready numeric, out on_hold numeric)
language sql stable set search_path = ''
as $$
  select
    coalesce(sum(e.net) filter (where not held), 0),
    coalesce(sum(e.net) filter (where held), 0)
  from (
    select e.net,
           (e.status = 'pending' and coalesce(e.available_at, now()) > now())
             or exists (select 1 from public.disputes d
                        where d.booking_id = e.booking_id and d.status in ('open', 'under_review')) as held
      from public.owner_earnings e
     where e.owner_id = p_owner and e.payout_id is null and e.status in ('pending', 'available')
  ) e
$$;

-- Pays everything that is ready to the owner's primary account. Used by
-- request_payout (instant) and run_scheduled_payouts (weekly / monthly).
create or replace function private.create_owner_payout(p_owner uuid, p_kind text, p_actor uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account public.owner_payout_accounts;
  v_amount  numeric(12, 2);
  v_id      uuid;
  v_sim     boolean := private.payment_mode() <> 'live';
  v_status  public.payout_status := case when private.payment_mode() <> 'live' then 'paid' else 'processing' end;
begin
  select * into v_account from public.owner_payout_accounts a where a.owner_id = p_owner and a.is_default;
  if not found then
    perform private.fail('NO_PAYOUT_ACCOUNT', 'Add a payout account first.');
  end if;

  -- One payout at a time per owner.
  perform 1 from public.owner_earnings e
   where e.owner_id = p_owner and e.payout_id is null and e.status in ('pending', 'available')
   for update;

  -- Ready = past its hold and not tied to an open dispute (the same rule as
  -- owner_payout_amounts). The rows are locked above, so the sum and the
  -- update below see the same earnings.
  select coalesce(sum(e.net), 0) into v_amount
    from public.owner_earnings e
   where e.owner_id = p_owner and e.payout_id is null
     and (e.status = 'available' or (e.status = 'pending' and coalesce(e.available_at, now()) <= now()))
     and not exists (select 1 from public.disputes d
                     where d.booking_id = e.booking_id and d.status in ('open', 'under_review'));
  if v_amount <= 0 then
    perform private.fail('NOTHING_TO_PAY', 'There is nothing ready to cash out yet.');
  end if;

  insert into public.owner_payouts (owner_id, payout_account_id, amount, status, kind, provider, is_simulated,
                                    scheduled_for, paid_at, created_by, period_end,
                                    account_label, account_name, channel)
  values (p_owner, v_account.id, v_amount, v_status, p_kind, case when v_sim then 'demo' end, v_sim,
          current_date, case when v_sim then now() end, p_actor, current_date,
          private.payout_account_label(v_account), v_account.account_name, v_account.channel)
  returning id into v_id;

  update public.owner_earnings e
     set status = 'paid_out', payout_id = v_id
   where e.owner_id = p_owner and e.payout_id is null
     and (e.status = 'available' or (e.status = 'pending' and coalesce(e.available_at, now()) <= now()))
     and not exists (select 1 from public.disputes d
                     where d.booking_id = e.booking_id and d.status in ('open', 'under_review'));

  perform private.notify(p_owner, 'payout', case when v_sim then 'Payout sent (simulated)' else 'Payout on its way' end,
    format('%s to %s%s.', 'PHP ' || to_char(v_amount, 'FM999,999,990.00'), private.payout_account_label(v_account),
           case when v_sim then '. Sample payout, no money moved' else '' end),
    'payout', v_id::text);

  return jsonb_build_object('payout_id', v_id, 'amount', v_amount, 'status', v_status, 'kind', p_kind,
                            'is_simulated', v_sim, 'account', private.payout_account_label(v_account),
                            'reference', private.payout_reference(v_id));
end;
$$;

-- App API ------------------------------------------------------------------------------------

-- Everything the Payouts screen shows, in App State shape.
create or replace function public.owner_payout_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_amounts record;
begin
  if not private.is_owner() then
    perform private.fail('OWNER_ONLY', 'Only owner accounts have payouts.');
  end if;
  select * into v_amounts from private.owner_payout_amounts(v_uid);
  return jsonb_build_object(
    'available', v_amounts.ready,
    'onHold', v_amounts.on_hold,
    'schedule', (select p.payout_schedule from public.owner_profiles p where p.user_id = v_uid),
    'accounts', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', a.id, 'ownerId', a.owner_id, 'channel', a.channel, 'provider', a.bank_name,
               'accountName', a.account_name, 'last4', a.account_last4, 'isPrimary', a.is_default)
             order by a.is_default desc, a.created_at)
        from public.owner_payout_accounts a where a.owner_id = v_uid), '[]'::jsonb),
    'payouts', coalesce((
      select jsonb_agg(x.j order by x.created_at desc)
        from (select p.created_at,
                     jsonb_build_object(
                       'id', p.id, 'ownerId', p.owner_id, 'amount', p.amount,
                       'accountLabel', coalesce(p.account_label,
                                                case when a.id is null then 'Removed account' else private.payout_account_label(a) end),
                       'accountName', coalesce(p.account_name, a.account_name, ''),
                       'channel', coalesce(p.channel, a.channel, 'bank'),
                       'status', p.status, 'kind', p.kind, 'createdAt', p.created_at, 'paidAt', p.paid_at,
                       'referenceCode', private.payout_reference(p.id), 'isSimulated', p.is_simulated) as j
                from public.owner_payouts p
                left join public.owner_payout_accounts a on a.id = p.payout_account_id
               where p.owner_id = v_uid
               order by p.created_at desc
               limit 30) x), '[]'::jsonb));
end;
$$;

-- "Cash out now".
create or replace function public.request_payout()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if not private.is_owner() then
    perform private.fail('OWNER_ONLY', 'Only owner accounts have payouts.');
  end if;
  return private.create_owner_payout(v_uid, 'instant', v_uid);
end;
$$;

-- Add or edit an account in demo payment mode (masked data only, flagged
-- simulated). In live payment mode the payout-account-upsert Edge Function
-- encrypts the full number and calls save_payout_account_secure_v2.
create or replace function public.save_payout_account(
  p_account_id uuid, p_channel text, p_bank_name text, p_account_name text, p_account_last4 text,
  p_make_primary boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if not private.is_owner() then
    perform private.fail('OWNER_ONLY', 'Only owner accounts have payout settings.');
  end if;
  if private.payment_mode() = 'live' then
    perform private.fail('USE_EDGE_FUNCTION', 'In live mode the payout-account-upsert Edge Function saves payout accounts.');
  end if;
  return private.store_payout_account(v_uid, p_account_id, p_channel, p_bank_name, p_account_name, p_account_last4,
                                      p_make_primary, true, null, null);
end;
$$;

-- Service role only (payout-account-upsert Edge Function, live payment mode).
create or replace function public.save_payout_account_secure_v2(
  p_owner_id uuid, p_account_id uuid, p_channel text, p_bank_name text, p_account_name text, p_account_last4 text,
  p_make_primary boolean, p_ciphertext text, p_key_version integer default 1)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from public.owner_profiles where user_id = p_owner_id) then
    perform private.fail('OWNER_ONLY', 'Payout accounts belong to owner accounts.');
  end if;
  return private.store_payout_account(p_owner_id, p_account_id, p_channel, p_bank_name, p_account_name, p_account_last4,
                                      p_make_primary, false, p_ciphertext, p_key_version);
end;
$$;

create or replace function private.store_payout_account(
  p_owner uuid, p_account_id uuid, p_channel text, p_bank_name text, p_account_name text, p_account_last4 text,
  p_make_primary boolean, p_simulated boolean, p_ciphertext text, p_key_version integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id       uuid := p_account_id;
  v_channel  text := coalesce(nullif(btrim(p_channel), ''), 'bank');
  v_count    integer;
  v_schedule text := coalesce((select p.payout_schedule from public.owner_profiles p where p.user_id = p_owner), 'manual');
  v_primary  boolean;
begin
  if v_channel not in ('bank', 'gcash', 'maya') then
    perform private.fail('INVALID_INPUT', 'Choose a bank account, GCash or Maya.');
  end if;
  if char_length(btrim(coalesce(p_bank_name, ''))) < 2 then
    perform private.fail('INVALID_INPUT', 'Choose the bank or e-wallet.');
  end if;
  if char_length(btrim(coalesce(p_account_name, ''))) < 3 then
    perform private.fail('INVALID_INPUT', 'Enter the account name as shown by your bank or e-wallet.');
  end if;
  if coalesce(p_account_last4, '') !~ '^[0-9]{4}$' then
    perform private.fail('INVALID_INPUT', 'Enter the account number.');
  end if;

  select count(*) into v_count from public.owner_payout_accounts a where a.owner_id = p_owner;
  if v_id is not null and not exists (select 1 from public.owner_payout_accounts a where a.id = v_id and a.owner_id = p_owner) then
    perform private.fail('NOT_FOUND', 'That payout account was not found.');
  end if;
  if v_id is null and v_count >= 3 then
    perform private.fail('LIMIT_REACHED', 'You can keep up to 3 payout accounts. Remove a backup account first.');
  end if;

  v_primary := v_count = 0 or coalesce(p_make_primary, false);
  if v_primary then
    update public.owner_payout_accounts set is_default = false
     where owner_id = p_owner and is_default and id is distinct from v_id;
  end if;

  if v_id is null then
    insert into public.owner_payout_accounts (owner_id, channel, bank_name, account_name, account_last4, schedule,
                                              is_default, is_simulated)
    values (p_owner, v_channel, btrim(p_bank_name), btrim(p_account_name), p_account_last4, v_schedule,
            v_primary, p_simulated)
    returning id into v_id;
  else
    update public.owner_payout_accounts
       set channel = v_channel, bank_name = btrim(p_bank_name), account_name = btrim(p_account_name),
           account_last4 = p_account_last4, is_simulated = p_simulated, verified_at = null, updated_at = now(),
           is_default = is_default or v_primary
     where id = v_id;
  end if;

  if p_ciphertext is not null then
    insert into private.payout_account_secrets (payout_account_id, account_number_ciphertext, key_version)
    values (v_id, p_ciphertext, coalesce(p_key_version, 1))
    on conflict (payout_account_id) do update
      set account_number_ciphertext = excluded.account_number_ciphertext, key_version = excluded.key_version, created_at = now();
  end if;
  return jsonb_build_object('payout_account_id', v_id, 'is_primary',
                            (select a.is_default from public.owner_payout_accounts a where a.id = v_id),
                            'is_simulated', p_simulated);
end;
$$;

create or replace function public.set_primary_payout_account(p_account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if not exists (select 1 from public.owner_payout_accounts a where a.id = p_account_id and a.owner_id = v_uid) then
    perform private.fail('NOT_FOUND', 'That payout account was not found.');
  end if;
  update public.owner_payout_accounts set is_default = false where owner_id = v_uid and is_default and id <> p_account_id;
  update public.owner_payout_accounts set is_default = true, updated_at = now() where id = p_account_id;
  return jsonb_build_object('payout_account_id', p_account_id, 'is_primary', true);
end;
$$;

create or replace function public.remove_payout_account(p_account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_primary boolean;
begin
  select a.is_default into v_primary from public.owner_payout_accounts a where a.id = p_account_id and a.owner_id = v_uid;
  if not found then
    perform private.fail('NOT_FOUND', 'That payout account was not found.');
  end if;
  if v_primary then
    perform private.fail('ACCOUNT_IS_PRIMARY', 'Make another account primary before removing this one.');
  end if;
  delete from public.owner_payout_accounts where id = p_account_id;
  return jsonb_build_object('removed', p_account_id);
end;
$$;

create or replace function public.set_payout_schedule(p_schedule text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
begin
  if not private.is_owner() then
    perform private.fail('OWNER_ONLY', 'Only owner accounts have payouts.');
  end if;
  if coalesce(p_schedule, '') not in ('manual', 'weekly', 'monthly') then
    perform private.fail('INVALID_INPUT', 'Choose manual, weekly or monthly.');
  end if;
  update public.owner_profiles set payout_schedule = p_schedule where user_id = v_uid;
  update public.owner_payout_accounts set schedule = p_schedule, updated_at = now() where owner_id = v_uid;
  return jsonb_build_object('schedule', p_schedule);
end;
$$;

-- Optional daily maintenance: weekly owners on Mondays, monthly on the 1st.
create or replace function private.run_scheduled_payouts()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := (now() at time zone private.setting_text('timezone', 'Asia/Manila'))::date;
  v_owner record;
  v_count integer := 0;
begin
  for v_owner in
    select p.user_id, p.payout_schedule
      from public.owner_profiles p
     where (p.payout_schedule = 'weekly' and extract(isodow from v_today) = 1)
        or (p.payout_schedule = 'monthly' and extract(day from v_today) = 1)
  loop
    begin
      perform private.create_owner_payout(v_owner.user_id, v_owner.payout_schedule, null);
      v_count := v_count + 1;
    exception when others then
      null; -- nothing ready or no account: skip this owner
    end;
  end loop;
  return v_count;
end;
$$;

-- Access ---------------------------------------------------------------------------------------
revoke all on function public.owner_payout_overview() from public, anon;
revoke all on function public.request_payout() from public, anon;
revoke all on function public.save_payout_account(uuid, text, text, text, text, boolean) from public, anon;
revoke all on function public.set_primary_payout_account(uuid) from public, anon;
revoke all on function public.remove_payout_account(uuid) from public, anon;
revoke all on function public.set_payout_schedule(text) from public, anon;
grant execute on function public.owner_payout_overview() to authenticated, service_role;
grant execute on function public.request_payout() to authenticated, service_role;
grant execute on function public.save_payout_account(uuid, text, text, text, text, boolean) to authenticated, service_role;
grant execute on function public.set_primary_payout_account(uuid) to authenticated, service_role;
grant execute on function public.remove_payout_account(uuid) to authenticated, service_role;
grant execute on function public.set_payout_schedule(text) to authenticated, service_role;

revoke all on function public.save_payout_account_secure_v2(uuid, uuid, text, text, text, text, boolean, text, integer)
  from public, anon, authenticated;
grant execute on function public.save_payout_account_secure_v2(uuid, uuid, text, text, text, text, boolean, text, integer)
  to service_role;

revoke all on function private.create_owner_payout(uuid, text, uuid) from public, anon, authenticated;
revoke all on function private.store_payout_account(uuid, uuid, text, text, text, text, boolean, boolean, text, integer)
  from public, anon, authenticated;
revoke all on function private.run_scheduled_payouts() from public, anon, authenticated;

-- #############################################################################
-- 17_profile_edit.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 17 · Edit profile (renters and owners)
-- -----------------------------------------------------------------------------
-- Profile → Edit profile saves the user's name, photo and mobile number in one
-- call:
--
--   select public.update_my_profile(
--     p_display_name  => 'Julia Santos',
--     p_phone         => '09171234567',      -- null or '' = keep the current number
--     p_avatar_url    => 'https://…',        -- null = keep the current photo
--     p_remove_avatar => false);             -- true = back to the default photo
--
-- The function runs with the caller's own rights (security invoker), so the
-- usual protections still apply: row level security (a user changes only their
-- own rows), the column grants of file 10, and the triggers of file 12 (a new
-- mobile number has to be verified again).
--
-- The app uploads a new photo to the public `avatars` bucket under
-- <user id>/profile/… (policies in file 09) and passes its URL here.
-- The store name, logo and cover of an owner are edited in Storefront settings
-- (owner_storefronts), not here.
--
-- Safe to run again. Run after 01–12, 14, and 16. No scheduled jobs.
-- =============================================================================

create or replace function public.update_my_profile(
  p_display_name  text,
  p_phone         text    default null,
  p_avatar_url    text    default null,
  p_remove_avatar boolean default false)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_type  public.account_type;
  v_name  text := btrim(regexp_replace(coalesce(p_display_name, ''), '\s+', ' ', 'g'));
  -- Same clean-up as sign-up (handle_new_user): keep digits and a leading +.
  v_phone text := regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g');
  v_photo text := nullif(btrim(coalesce(p_avatar_url, '')), '');
begin
  if v_uid is null then
    perform private.fail('NOT_SIGNED_IN', 'Log in to edit your profile.');
  end if;

  select p.account_type into v_type from public.profiles p where p.id = v_uid;
  if not found then
    perform private.fail('NOT_FOUND', 'Your profile could not be found. Log out, then log in again.');
  end if;

  if char_length(v_name) < 3 or char_length(v_name) > 80 then
    perform private.fail('INVALID_NAME', 'Enter your first and last name (3 to 80 characters).');
  end if;
  if v_phone <> '' and v_phone !~ '^\+?[0-9]{10,15}$' then
    perform private.fail('INVALID_PHONE', 'Enter a mobile number with 10 to 13 digits.');
  end if;
  if v_photo is not null and (v_photo !~ '^https://' or char_length(v_photo) > 2048) then
    perform private.fail('INVALID_PHOTO', 'That photo could not be saved. Choose it again.');
  end if;

  update public.profiles p
     set display_name = v_name,
         avatar_url = case when coalesce(p_remove_avatar, false) then null
                           else coalesce(v_photo, p.avatar_url) end
   where p.id = v_uid;

  if v_phone <> '' then
    if v_type = 'renter' then
      update public.renter_profiles r set phone = v_phone
       where r.user_id = v_uid and r.phone is distinct from v_phone;
    elsif v_type = 'owner' then
      update public.owner_profiles o set phone = v_phone
       where o.user_id = v_uid and o.phone is distinct from v_phone;
    end if;
  end if;

  return jsonb_build_object(
    'displayName', v_name,
    'avatarUrl', (select coalesce(p.avatar_url, '') from public.profiles p where p.id = v_uid),
    'phoneChanged', v_phone <> '');
end;
$$;

comment on function public.update_my_profile(text, text, text, boolean) is
  'Edit profile: the signed-in user''s name, photo and mobile number. Runs with the caller''s rights.';

revoke all on function public.update_my_profile(text, text, text, boolean) from public, anon;
grant execute on function public.update_my_profile(text, text, text, boolean) to authenticated;

-- #############################################################################
-- 19_full_app_v2_native_auth.sql (demo parts left out)
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 19 · v2: native FlutterFlow auth + staging demo admin
-- -----------------------------------------------------------------------------
-- 1. FlutterFlow's native Supabase sign-up cannot send user metadata, so a new
--    login starts without an account type (handle_new_user leaves it null).
--    The app calls choose_account_type() once, right after sign-up, to become a
--    Customer (renter) or Host (owner). The type stays permanent afterwards.
-- 2. A demo Master Admin (admin@ovrino.demo) for Marketplace review, created
--    only outside production, with limited operations rights and no MFA.
-- Safe to run more than once.
-- =============================================================================

-- account_type stays permanent once set. The first assignment (null -> value)
-- is allowed from server code only (choose_account_type runs as definer).
create or replace function private.protect_profile()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.id <> old.id
     or (old.account_type is not null and new.account_type is distinct from old.account_type)
     or (old.account_type is null and new.account_type is not null and not private.is_privileged_context()) then
    perform private.fail('IMMUTABLE', 'The account type of a login can never change. Create a separate account instead.');
  end if;
  if not private.is_privileged_context()
     and (new.verification_status is distinct from old.verification_status
          or new.account_status is distinct from old.account_status
          or new.is_demo is distinct from old.is_demo
          or new.created_at is distinct from old.created_at) then
    perform private.fail('NOT_ALLOWED', 'These profile fields are managed by Ovrino.');
  end if;
  return new;
end;
$$;

create or replace function public.choose_account_type(
  p_account_type  text,
  p_display_name  text default null,
  p_phone         text default null,
  p_business_name text default null,
  p_business_type text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_type  public.account_type;
  v_old   public.account_type;
  v_email text;
  v_name  text;
  v_phone text;
  v_store text;
  v_btype text;
begin
  if v_uid is null then
    perform private.fail('NOT_SIGNED_IN', 'Sign in first.');
  end if;
  if coalesce(p_account_type, '') not in ('renter', 'owner') then
    perform private.fail('INVALID_ROLE', 'Choose Customer or Host.');
  end if;
  if exists (select 1 from public.platform_admins a where a.user_id = v_uid and a.revoked_at is null) then
    perform private.fail('STAFF_ACCOUNT', 'Staff logins do not have a customer or host role.');
  end if;

  select p.account_type into v_old from public.profiles p where p.id = v_uid for update;
  if not found then
    perform private.fail('NOT_FOUND', 'Your profile is not ready yet. Try again in a moment.');
  end if;
  if v_old is not null then
    perform private.fail('ROLE_ALREADY_SET', 'This account already has a role.');
  end if;

  v_type  := p_account_type::public.account_type;
  select lower(coalesce(u.email, '')) into v_email from auth.users u where u.id = v_uid;
  v_name  := left(btrim(coalesce(nullif(btrim(p_display_name), ''), nullif(split_part(v_email, '@', 1), ''), 'Ovrino user')), 80);
  v_phone := regexp_replace(coalesce(p_phone, ''), '[^0-9+]', '', 'g');
  if v_phone !~ '^\+?[0-9]{10,15}$' then
    v_phone := null;
  end if;

  update public.profiles
     set account_type = v_type, display_name = v_name, updated_at = now()
   where id = v_uid;

  if v_type = 'renter' then
    insert into public.renter_profiles (user_id, email, phone)
    values (v_uid, nullif(v_email, ''), v_phone)
    on conflict (user_id) do nothing;
  else
    v_store := left(btrim(coalesce(nullif(btrim(p_business_name), ''), v_name || ' Rentals')), 80);
    if char_length(v_store) < 2 then
      v_store := 'Ovrino Store';
    end if;
    v_btype := left(coalesce(nullif(btrim(p_business_type), ''), 'Rental business'), 80);

    insert into public.owner_profiles (user_id, email, phone, legal_name, business_type)
    values (v_uid, nullif(v_email, ''), v_phone, v_store, v_btype)
    on conflict (user_id) do nothing;

    insert into public.owner_storefronts (owner_id, store_name, slug, business_type_label)
    values (v_uid, v_store, private.slugify(v_store) || '-' || substr(replace(v_uid::text, '-', ''), 1, 6), v_btype)
    on conflict (owner_id) do nothing;
  end if;

  return jsonb_build_object('account_type', v_type, 'display_name', v_name);
end;
$$;

revoke all on function public.choose_account_type(text, text, text, text, text) from public, anon;
grant execute on function public.choose_account_type(text, text, text, text, text) to authenticated;

-- -----------------------------------------------------------------------------
-- (Staging demo data left out of the buyer installer.)

-- #############################################################################
-- 20_full_app_v2_read_models.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App · 20 · v2 read models
-- -----------------------------------------------------------------------------
-- One view per screen list, so the FlutterFlow app reads Supabase natively
-- (one query per list) instead of copying data into App State.
-- Every view runs with the CALLER's permissions (security_invoker), so the
-- row-level security policies of file 10 still decide what a Customer, a Host
-- or an Admin can see. Labels, tones and booking groups are computed here once.
-- Safe to run more than once.
-- =============================================================================

-- Human label for any status value used by the app.
create or replace function public.status_label(p_status text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_status
    when 'draft' then 'Draft'
    when 'pendingPayment' then 'Waiting for payment'
    when 'requested' then 'Requested'
    when 'accepted' then 'Accepted'
    when 'declined' then 'Declined'
    when 'canceled' then 'Canceled'
    when 'expired' then 'Expired'
    when 'awaitingHandover' then 'Awaiting handover'
    when 'active' then 'Active'
    when 'returnPending' then 'Return pending'
    when 'inspectionPending' then 'Inspection pending'
    when 'completed' then 'Completed'
    when 'disputed' then 'Disputed'
    when 'scheduled' then 'Scheduled'
    when 'inProgress' then 'In progress'
    when 'completionPending' then 'Completion pending'
    when 'paused' then 'Paused'
    when 'archived' then 'Archived'
    when 'unsubmitted' then 'Not submitted'
    when 'pending' then 'In review'
    when 'approved' then 'Approved'
    when 'rejected' then 'Rejected'
    when 'open' then 'Open'
    when 'under_review' then 'Under review'
    when 'resolved' then 'Resolved'
    when 'closed' then 'Closed'
    when 'paid' then 'Paid'
    when 'unpaid' then 'Unpaid'
    when 'processing' then 'Processing'
    when 'succeeded' then 'Paid'
    when 'failed' then 'Failed'
    when 'refunded' then 'Refunded'
    when 'partially_refunded' then 'Partly refunded'
    when 'held' then 'Deposit held'
    when 'released' then 'Deposit returned'
    when 'partially_released' then 'Deposit partly returned'
    when 'forfeited' then 'Deposit kept'
    when 'available' then 'Available'
    when 'paid_out' then 'Paid out'
    when 'reversed' then 'Reversed'
    when 'flagged' then 'Flagged'
    when 'removed' then 'Removed'
    when 'suspended' then 'Suspended'
    when 'banned' then 'Banned'
    when 'deactivated' then 'Deactivated'
    else initcap(replace(coalesce(p_status, ''), '_', ' '))
  end
$$;

-- success | warning | danger | info | neutral (the app maps tones to colours).
create or replace function public.status_tone(p_status text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_status in ('active', 'accepted', 'completed', 'approved', 'scheduled', 'paid', 'succeeded',
                      'resolved', 'released', 'available', 'paid_out') then 'success'
    when p_status in ('requested', 'pending', 'pendingPayment', 'awaitingHandover', 'returnPending',
                      'inspectionPending', 'completionPending', 'paused', 'open', 'under_review',
                      'processing', 'held', 'unpaid', 'flagged') then 'warning'
    when p_status in ('declined', 'canceled', 'rejected', 'disputed', 'failed', 'expired', 'banned',
                      'suspended', 'forfeited', 'reversed', 'removed', 'refunded', 'partially_refunded') then 'danger'
    when p_status in ('inProgress') then 'info'
    else 'neutral'
  end
$$;

-- upcoming | active | completed | closed (the booking tabs).
create or replace function public.booking_group(p_status text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_status in ('pendingPayment', 'requested', 'accepted', 'awaitingHandover', 'scheduled') then 'upcoming'
    when p_status in ('active', 'inProgress', 'returnPending', 'inspectionPending', 'completionPending', 'disputed') then 'active'
    when p_status = 'completed' then 'completed'
    else 'closed'
  end
$$;

-- Cover photo of a listing ('' when none). Runs with the caller's permissions.
create or replace function public.listing_cover(p_listing_id uuid)
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce((select i.url from public.listing_images i
                   where i.listing_id = p_listing_id
                   order by i.is_cover desc, i.sort_order, i.created_at
                   limit 1), '')
$$;

-- Listings with category, cover and store (marketplace, host and admin lists).
create or replace view public.market_listings with (security_invoker = true) as
select l.id, l.owner_id, l.type::text as listing_type, l.category_id,
       c.name as category_name, c.slug as category_slug, coalesce(pc.slug, c.slug) as section_slug,
       l.title, l.description, coalesce(l.condition, '') as condition,
       l.base_price::float8 as base_price, l.pricing_unit, l.deposit_amount::float8 as deposit_amount,
       l.delivery_fee::float8 as delivery_fee, l.quantity_total, coalesce(l.location_label, '') as location_label,
       l.delivery_methods, coalesce(l.rating_average, 0)::float8 as rating_average, coalesce(l.review_count, 0) as review_count,
       l.status::text as status, public.status_label(l.status::text) as status_label, public.status_tone(l.status::text) as status_tone,
       l.moderation_status::text as moderation_status, l.terms_id,
       public.listing_cover(l.id) as cover_url,
       coalesce(s.store_name, '') as store_name, coalesce(s.logo_url, '') as store_logo_url,
       l.published_at, l.created_at, l.updated_at
from public.listings l
join public.categories c on c.id = l.category_id
left join public.categories pc on pc.id = c.parent_id
left join public.owner_storefronts s on s.owner_id = l.owner_id;

-- Bookings with listing, people, labels and tab group.
create or replace view public.booking_cards with (security_invoker = true) as
select b.id, b.reference_code, b.listing_id, coalesce(l.title, 'Listing') as listing_title,
       b.listing_type::text as listing_type, public.listing_cover(b.listing_id) as cover_url,
       b.renter_id, coalesce(rp.display_name, 'Customer') as customer_name, coalesce(rp.avatar_url, '') as customer_avatar,
       b.owner_id, coalesce(s.store_name, 'Host') as store_name, coalesce(s.logo_url, '') as store_logo_url,
       b.start_at, b.end_at, b.quantity, coalesce(b.fulfillment, '') as fulfillment,
       b.status::text as status, public.status_label(b.status::text) as status_label,
       public.status_tone(b.status::text) as status_tone, public.booking_group(b.status::text) as status_group,
       b.payment_status::text as payment_status, public.status_label(b.payment_status::text) as payment_label,
       b.subtotal::float8 as subtotal, b.renter_fee::float8 as service_fee, b.owner_commission::float8 as host_commission,
       b.delivery_fee::float8 as delivery_fee, b.deposit::float8 as deposit, b.total_due::float8 as total_due,
       (b.subtotal - b.owner_commission)::float8 as host_payout,
       coalesce(b.terms_snapshot, '') as terms_snapshot, coalesce(b.notes, '') as notes,
       coalesce(b.cancel_reason, '') as cancel_reason, b.is_simulated, b.created_at, b.updated_at
from public.bookings b
left join public.listings l on l.id = b.listing_id
left join public.profiles rp on rp.id = b.renter_id
left join public.owner_storefronts s on s.owner_id = b.owner_id;

-- Conversations from the signed-in user's side.
create or replace view public.thread_cards with (security_invoker = true) as
select cv.id, cv.conversation_key, cv.listing_id, coalesce(l.title, '') as listing_title,
       public.listing_cover(cv.listing_id) as cover_url, cv.booking_id, cv.renter_id, cv.owner_id,
       case when cv.renter_id = (select auth.uid()) then coalesce(s.store_name, op.display_name, 'Host')
            else coalesce(rp.display_name, 'Customer') end as other_name,
       case when cv.renter_id = (select auth.uid()) then coalesce(nullif(s.logo_url, ''), op.avatar_url, '')
            else coalesce(rp.avatar_url, '') end as other_avatar,
       cv.last_message_at, coalesce(cv.last_message_preview, '') as last_message_preview,
       (select count(*)::int from public.messages m
          left join public.conversation_participants cp
            on cp.conversation_id = m.conversation_id and cp.user_id = (select auth.uid())
         where m.conversation_id = cv.id and m.sender_id <> (select auth.uid())
           and (cp.last_read_at is null or m.created_at > cp.last_read_at)) as unread_count,
       cv.created_at
from public.conversations cv
left join public.listings l on l.id = cv.listing_id
left join public.profiles rp on rp.id = cv.renter_id
left join public.profiles op on op.id = cv.owner_id
left join public.owner_storefronts s on s.owner_id = cv.owner_id;

-- Reviews with author and listing.
create or replace view public.review_cards with (security_invoker = true) as
select r.id, r.booking_id, r.listing_id, coalesce(l.title, '') as listing_title, r.author_id,
       coalesce(p.display_name, 'Customer') as author_name, coalesce(p.avatar_url, '') as author_avatar,
       r.owner_id, coalesce(s.store_name, '') as store_name, r.stars::int as stars, coalesce(r.comment, '') as comment,
       coalesce(r.owner_response, '') as host_response, r.owner_responded_at as host_responded_at,
       r.is_visible, r.created_at
from public.listing_reviews r
left join public.listings l on l.id = r.listing_id
left join public.profiles p on p.id = r.author_id
left join public.owner_storefronts s on s.owner_id = r.owner_id;

-- Saved listings of the signed-in customer.
create or replace view public.saved_cards with (security_invoker = true) as
select sv.user_id, sv.listing_id, sv.created_at as saved_at, m.title, m.listing_type, m.cover_url, m.base_price,
       m.pricing_unit, m.location_label, m.rating_average, m.review_count, m.store_name, m.status
from public.saved_listings sv
join public.market_listings m on m.id = sv.listing_id;

-- Host earnings with booking and listing.
create or replace view public.earning_cards with (security_invoker = true) as
select e.id, e.owner_id, e.booking_id, coalesce(b.reference_code, '') as booking_ref, coalesce(l.title, '') as listing_title,
       e.kind, e.gross::float8 as gross, e.commission::float8 as commission, e.net::float8 as net,
       e.status::text as status, public.status_label(e.status::text) as status_label, public.status_tone(e.status::text) as status_tone,
       e.available_at, e.payout_id, e.is_simulated, e.created_at
from public.owner_earnings e
left join public.bookings b on b.id = e.booking_id
left join public.listings l on l.id = b.listing_id;

-- Payouts with the host's store (admin list; hosts see their own).
create or replace view public.payout_cards with (security_invoker = true) as
select po.id, po.owner_id, coalesce(s.store_name, '') as store_name, po.amount::float8 as amount, po.currency,
       po.status::text as status, public.status_label(po.status::text) as status_label, public.status_tone(po.status::text) as status_tone,
       coalesce(po.kind, '') as kind, coalesce(po.account_label, '') as account_label, coalesce(po.account_name, '') as account_name,
       coalesce(po.channel, '') as channel, coalesce(po.provider_ref, '') as provider_ref, po.is_simulated,
       po.scheduled_for, po.paid_at, po.created_at
from public.owner_payouts po
left join public.owner_storefronts s on s.owner_id = po.owner_id;

-- Disputes with booking, listing and reporter.
create or replace view public.dispute_cards with (security_invoker = true) as
select d.id, d.booking_id, coalesce(b.reference_code, '') as booking_ref, coalesce(l.title, '') as listing_title,
       b.renter_id, b.owner_id, d.reporter_id, coalesce(p.display_name, '') as reporter_name,
       d.type, d.description, d.status::text as status, public.status_label(d.status::text) as status_label,
       public.status_tone(d.status::text) as status_tone, coalesce(d.owner_response, '') as host_response,
       coalesce(d.resolution, '') as resolution, d.resolved_at, d.created_at
from public.disputes d
left join public.bookings b on b.id = d.booking_id
left join public.listings l on l.id = b.listing_id
left join public.profiles p on p.id = d.reporter_id;

-- Support tickets with the sender (admin list; users see their own).
create or replace view public.ticket_cards with (security_invoker = true) as
select t.id, t.user_id, coalesce(p.display_name, '') as user_name, coalesce(p.account_type::text, '') as account_type,
       t.topic, t.message, t.booking_id, t.status::text as status, public.status_label(t.status::text) as status_label,
       public.status_tone(t.status::text) as status_tone, coalesce(t.admin_notes, '') as admin_notes, t.created_at, t.updated_at
from public.support_tickets t
left join public.profiles p on p.id = t.user_id;

-- Verification requests with the person (admin queue; users see their own).
create or replace view public.verification_cards with (security_invoker = true) as
select v.id, v.user_id, coalesce(p.display_name, '') as user_name, coalesce(p.account_type::text, '') as account_type,
       v.kind::text as kind, coalesce(v.document_type, '') as document_type, v.status::text as status,
       public.status_label(v.status::text) as status_label, public.status_tone(v.status::text) as status_tone,
       coalesce(v.rejection_reason, '') as rejection_reason, v.contact_verified, v.is_simulated,
       v.submitted_at, v.reviewed_at, v.created_at
from public.verification_requests v
left join public.profiles p on p.id = v.user_id;

-- People (admin user list; anyone sees public, non-banned profiles).
create or replace view public.member_cards with (security_invoker = true) as
select p.id, p.display_name, coalesce(p.avatar_url, '') as avatar_url,
       coalesce(p.account_type::text, 'staff') as account_type,
       p.verification_status::text as verification_status, public.status_label(p.verification_status::text) as verification_label,
       p.account_status::text as account_status, public.status_label(p.account_status::text) as account_label,
       public.status_tone(p.account_status::text) as account_tone, coalesce(s.store_name, '') as store_name,
       p.is_demo, p.created_at
from public.profiles p
left join public.owner_storefronts s on s.owner_id = p.id;

-- Payments (admin; parties see their own).
create or replace view public.payment_cards with (security_invoker = true) as
select pt.id, pt.booking_id, coalesce(b.reference_code, '') as booking_ref, coalesce(l.title, '') as listing_title,
       pt.payer_id, coalesce(p.display_name, '') as payer_name, pt.owner_id, pt.provider, coalesce(pt.method_type, '') as method_type,
       pt.amount::float8 as amount, coalesce(pt.refunded_amount, 0)::float8 as refunded_amount, pt.currency,
       pt.status::text as status, public.status_label(pt.status::text) as status_label, public.status_tone(pt.status::text) as status_tone,
       pt.is_simulated, pt.paid_at, pt.created_at
from public.payment_transactions pt
left join public.bookings b on b.id = pt.booking_id
left join public.listings l on l.id = b.listing_id
left join public.profiles p on p.id = pt.payer_id;

-- Admin audit log with the admin's name.
create or replace view public.audit_cards with (security_invoker = true) as
select a.id, a.admin_id, coalesce(p.display_name, 'System') as admin_name, a.action, a.target_type, a.target_id,
       coalesce(a.reason, '') as reason, a.created_at
from public.admin_audit_logs a
left join public.profiles p on p.id = a.admin_id;

-- Admin team.
create or replace view public.team_cards with (security_invoker = true) as
select a.user_id, coalesce(p.display_name, '') as display_name, a.role::text as role, a.is_active, a.require_mfa,
       a.granted_at, a.revoked_at, coalesce(a.notes, '') as notes
from public.platform_admins a
left join public.profiles p on p.id = a.user_id;

grant select on public.market_listings, public.booking_cards, public.thread_cards, public.review_cards,
  public.saved_cards, public.earning_cards, public.payout_cards, public.dispute_cards, public.ticket_cards,
  public.verification_cards, public.member_cards, public.payment_cards, public.audit_cards, public.team_cards
  to authenticated;
grant select on public.market_listings, public.review_cards, public.member_cards to anon;
grant execute on function public.status_label(text), public.status_tone(text), public.booking_group(text),
  public.listing_cover(uuid) to anon, authenticated;

-- #############################################################################
-- 21_full_app_v2_support.sql (demo parts left out)
-- #############################################################################

-- 21_full_app_v2_support.sql
-- Full App v2: server functions the native FlutterFlow screens call through the
-- "OvrinoServer" API group, plus protection for the shared demo accounts.
--
-- 1. quote_booking()        price quote for the checkout screen, same formula as
--                           private.create_booking_hold (the booking itself).
-- 2. admin_update_ticket()  support desk: change a ticket's status and notes,
--                           audited and notified.
-- 3. Demo protection        outside production, demo accounts cannot be suspended,
--                           demoted or given staff roles, so every reviewer can
--                           sign in as Julia (customer), Marco (host) and the admin.
-- 4. Demo admin             staging-only admin@ovrino.demo becomes super_admin so
--                           every console page (payments, payouts, audit, team)
--                           has data to show.

-- 1. Price quote ---------------------------------------------------------------
create or replace function public.quote_booking(
  p_listing_id uuid,
  p_start_date date,
  p_end_date date default null,
  p_quantity integer default 1,
  p_fulfillment text default 'Pickup')
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_listing  public.listings;
  v_terms    public.booking_terms;
  v_start    date := p_start_date;
  v_end      date := coalesce(p_end_date, p_start_date);
  v_qty      integer;
  v_units    integer;
  v_min      integer;
  v_subtotal numeric;
  v_fee      numeric;
  v_delivery numeric;
  v_deposit  numeric;
begin
  select * into v_listing from public.listings where id = p_listing_id;
  if not found or (v_listing.status <> 'active' and v_listing.owner_id is distinct from (select auth.uid())) then
    perform private.fail('LISTING_UNAVAILABLE', 'This listing is not available for booking.');
  end if;
  if v_start is null then
    perform private.fail('INVALID_DATES', 'Pick a start date.');
  end if;
  if v_listing.type = 'service' then
    v_end := v_start;
    v_qty := 1;
  else
    v_qty := greatest(coalesce(p_quantity, 1), 1);
  end if;
  if v_end < v_start then
    perform private.fail('INVALID_DATES', 'Pick a return day on or after the start day.');
  end if;

  select * into v_terms from public.booking_terms where id = v_listing.terms_id;
  v_units    := case when v_listing.type = 'service' then 1 else v_end - v_start + 1 end;
  v_min      := coalesce(v_terms.minimum_duration, 1);
  v_subtotal := case when v_listing.type = 'service' then v_listing.base_price
                     else v_listing.base_price * v_units * v_qty end;
  v_fee      := round(v_subtotal * private.setting_numeric('renter_fee_rate', 0.05), 0);
  v_delivery := case when p_fulfillment = 'Delivery'
                     then coalesce(v_listing.delivery_fee, private.setting_numeric('delivery_fee', 150)) else 0 end;
  v_deposit  := case when v_listing.type = 'service' then v_listing.deposit_amount
                     else v_listing.deposit_amount * v_qty end;

  return jsonb_build_object(
    'listing_id',    v_listing.id,
    'start_date',    v_start,
    'end_date',      v_end,
    'units',         v_units,
    'quantity',      v_qty,
    'unit_price',    v_listing.base_price,
    'subtotal',      v_subtotal,
    'service_fee',   v_fee,
    'delivery_fee',  v_delivery,
    'deposit',       v_deposit,
    'total_due',     v_subtotal + v_fee + v_delivery + v_deposit,
    'currency',      private.setting_text('currency', 'PHP'),
    'minimum_days',  v_min,
    'meets_minimum', v_listing.type <> 'physical' or v_units >= v_min,
    'summary',       case when v_listing.type = 'service' then '1 session'
                          else format('%s day%s x %s', v_units, case when v_units = 1 then '' else 's' end, v_qty) end);
end;
$$;

revoke all on function public.quote_booking(uuid, date, date, integer, text) from public;
grant execute on function public.quote_booking(uuid, date, date, integer, text) to anon, authenticated;

-- 2. Support desk -----------------------------------------------------------------
create or replace function public.admin_update_ticket(
  p_ticket_id uuid,
  p_status public.ticket_status,
  p_notes text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_before public.support_tickets;
  v_after  public.support_tickets;
  v_note   text := nullif(btrim(coalesce(p_notes, '')), '');
begin
  perform private.require_admin('support.manage');
  select * into v_before from public.support_tickets where id = p_ticket_id for update;
  if not found then
    perform private.fail('NOT_FOUND', 'This support ticket no longer exists.');
  end if;
  if p_status is null then
    perform private.fail('INVALID_STATUS', 'Choose a status for the ticket.');
  end if;

  update public.support_tickets
     set status = p_status,
         admin_notes = coalesce(v_note, admin_notes),
         updated_at = now()
   where id = p_ticket_id
  returning * into v_after;

  perform private.log_admin_action('support.update', 'support_ticket', p_ticket_id::text,
    jsonb_build_object('status', v_before.status, 'admin_notes', v_before.admin_notes),
    jsonb_build_object('status', v_after.status, 'admin_notes', v_after.admin_notes),
    coalesce(v_note, format('Status set to %s', p_status)));

  if v_before.status is distinct from v_after.status then
    perform private.notify(v_after.user_id, 'support', 'Support request updated',
      format('Your request "%s" is now %s.', v_after.topic, v_after.status), 'support', p_ticket_id::text);
  end if;

  return jsonb_build_object('id', v_after.id, 'status', v_after.status, 'admin_notes', v_after.admin_notes);
end;
$$;

revoke all on function public.admin_update_ticket(uuid, public.ticket_status, text) from public;
grant execute on function public.admin_update_ticket(uuid, public.ticket_status, text) to authenticated;

-- 3. Demo protection (non-production only) ----------------------------------------
create or replace function private.protect_demo_profile()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
begin
  if private.current_environment() <> 'production'
     and old.is_demo
     and not private.is_seeding()
     and new.account_status is distinct from old.account_status
     and new.account_status <> 'active' then
    perform private.fail('DEMO_PROTECTED',
      'Demo accounts stay active so every reviewer can sign in. Try this on an account you created.');
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_protect_demo on public.profiles;
create trigger profiles_protect_demo
  before update of account_status on public.profiles
  for each row execute function private.protect_demo_profile();

create or replace function private.protect_demo_staff()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_profile public.profiles;
  v_user    uuid := case when tg_op = 'DELETE' then old.user_id else new.user_id end;
begin
  if private.current_environment() = 'production' or private.is_seeding() then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  select * into v_profile from public.profiles where id = v_user;
  if not found or not v_profile.is_demo then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op = 'INSERT' and v_profile.account_type is not null then
    perform private.fail('DEMO_PROTECTED', 'Demo customers and hosts cannot be given staff roles.');
  end if;
  if tg_op = 'DELETE'
     or (tg_op = 'UPDATE' and (not new.is_active or new.revoked_at is not null or new.role is distinct from old.role)) then
    perform private.fail('DEMO_PROTECTED', 'The demo admin keeps its role so every reviewer can open the console.');
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

drop trigger if exists platform_admins_protect_demo on public.platform_admins;
create trigger platform_admins_protect_demo
  before insert or update or delete on public.platform_admins
  for each row execute function private.protect_demo_staff();

-- (Staging demo data left out of the buyer installer.)

-- #############################################################################
-- 22_full_app_v2_save_listing.sql
-- #############################################################################

-- 22_full_app_v2_save_listing.sql
-- Full App v2: save_listing() is a flat-argument wrapper around upsert_listing(jsonb)
-- for the native listing editor. FlutterFlow API calls send plain text, numbers
-- and booleans, so lists travel as text: delivery methods comma-separated and
-- photo URLs newline-separated. Blank entries are ignored. upsert_listing keeps
-- every rule (owner only, categories, terms, https photos, publish checks).

create or replace function public.save_listing(
  p_id text default null,
  p_type text default 'physical',
  p_category text default null,
  p_title text default null,
  p_description text default null,
  p_condition text default null,
  p_quantity integer default 1,
  p_pricing_unit text default null,
  p_price numeric default 0,
  p_deposit numeric default 0,
  p_location text default null,
  p_methods text default null,
  p_terms text default null,
  p_photos text default null)
returns jsonb
language sql
security invoker
set search_path to ''
as $$
  select public.upsert_listing(jsonb_strip_nulls(jsonb_build_object(
    'id',               nullif(btrim(coalesce(p_id, '')), ''),
    'type',             nullif(btrim(coalesce(p_type, '')), ''),
    'category',         nullif(btrim(coalesce(p_category, '')), ''),
    'title',            p_title,
    'description',      p_description,
    'condition',        p_condition,
    'quantity_total',   p_quantity,
    'pricing_unit',     nullif(btrim(coalesce(p_pricing_unit, '')), ''),
    'base_price',       p_price,
    'deposit_amount',   p_deposit,
    'location_label',   p_location,
    'delivery_methods', (select coalesce(jsonb_agg(m), '[]'::jsonb)
                           from (select btrim(x) m from unnest(string_to_array(coalesce(p_methods, ''), ',')) x) s
                          where m <> ''),
    'terms_id',         nullif(btrim(coalesce(p_terms, '')), ''),
    'images',           (select coalesce(jsonb_agg(u order by n), '[]'::jsonb)
                           from (select btrim(x) u, n from regexp_split_to_table(coalesce(p_photos, ''), E'[|\\n]') with ordinality t(x, n)) s
                          where u <> ''))));
$$;

revoke all on function public.save_listing(text, text, text, text, text, text, integer, text, numeric, numeric, text, text, text, text) from public;
grant execute on function public.save_listing(text, text, text, text, text, text, integer, text, numeric, numeric, text, text, text, text) to authenticated;

-- #############################################################################
-- 23_full_app_v2_commission.sql
-- #############################################################################

-- 23_full_app_v2_commission.sql
-- Master Admin: Ovrino's business model is a host-only commission on every
-- completed booking (customers pay the listed price; the platform keeps a share
-- of the host's payout). The Master Admin sets the rate. This migration adds:
--
-- 1. The commission rate is public (hosts and customers can read it) and the
--    server keeps it between 0 and 30%, whatever client sends it.
-- 2. platform_summary: one row with what Ovrino earned (Master Admin only).
-- 3. host_performance: one row per host with products, bookings, sales,
--    commission and payments (Master Admin only).
-- 4. payment_cards also carries the commission of the payment's booking.
--
-- "Earned" means the booking is completed; canceled and refunded bookings never
-- count. Bookings still running are "on the way". Each booking keeps the rate it
-- was made at (bookings.owner_commission), so a rate change applies to new ones.

-- 1. Settings -------------------------------------------------------------------
update public.platform_settings
   set is_public = true,
       description = 'Ovrino''s commission on each completed booking, taken from the host''s payout (host-only model). '
                     'Set by the Master Admin from 0 to 0.30; applies to new bookings.'
 where key = 'owner_commission_rate';

update public.platform_settings
   set description = 'Customer service fee added at checkout. 0 in the host-only commission model.'
 where key = 'renter_fee_rate';

create or replace function private.check_commission_rate()
returns trigger
language plpgsql
set search_path to ''
as $$
begin
  if new.key = 'owner_commission_rate'
     and (jsonb_typeof(new.value) is distinct from 'number'
          or (new.value #>> '{}')::numeric < 0
          or (new.value #>> '{}')::numeric > 0.30) then
    perform private.fail('INVALID_RATE', 'The commission rate must be from 0% to 30%.');
  end if;
  return new;
end;
$$;

drop trigger if exists platform_settings_commission_rate on public.platform_settings;
create trigger platform_settings_commission_rate
  before insert or update on public.platform_settings
  for each row execute function private.check_commission_rate();

-- When a booking was completed: from its status history, else its last update
-- (older seeded rows have no history).
create or replace function private.completed_at(p_booking_id uuid, p_updated_at timestamptz)
returns timestamptz
language sql
stable
set search_path to ''
as $$
  select coalesce((select max(h.created_at) from public.booking_status_history h
                    where h.booking_id = p_booking_id and h.to_status = 'completed'), p_updated_at)
$$;

grant execute on function private.completed_at(uuid, timestamptz) to authenticated;

-- 2. What Ovrino earned (one row; empty unless the viewer has analytics.read) -----
create or replace view public.platform_summary with (security_invoker = true) as
with b as (
  select bk.id, bk.owner_id, bk.status::text as status, bk.subtotal, bk.owner_commission,
         private.completed_at(bk.id, bk.updated_at) as done_at
  from public.bookings bk
), open_status(s) as (
  values ('requested'), ('accepted'), ('awaitingHandover'), ('active'), ('returnPending'),
         ('inspectionPending'), ('scheduled'), ('inProgress'), ('completionPending')
)
select 1 as id,
       coalesce((select (s.value #>> '{}')::float8 from public.platform_settings s where s.key = 'owner_commission_rate'), 0) as commission_rate,
       coalesce((select sum(owner_commission) from b where status = 'completed'), 0)::float8 as commission_total,
       coalesce((select sum(owner_commission) from b where status = 'completed' and done_at >= now() - interval '30 days'), 0)::float8 as commission_30d,
       (select count(*) from b where status = 'completed')::int as completed_total,
       (select count(*) from b where status = 'completed' and done_at >= now() - interval '30 days')::int as completed_30d,
       coalesce((select sum(subtotal) from b where status = 'completed'), 0)::float8 as sales_total,
       coalesce((select sum(owner_commission) from b where status in (select s from open_status)), 0)::float8 as pending_commission,
       (select count(*) from b where status in (select s from open_status))::int as pending_total,
       (select count(*) from public.profiles p where p.account_type = 'owner')::int as hosts_total,
       (select count(*) from public.profiles p where p.account_type = 'renter')::int as customers_total,
       (select count(*) from public.listings l where l.status = 'active')::int as live_listings,
       (select count(*) from public.verification_requests v join public.profiles p on p.id = v.user_id
         where v.status = 'pending' and p.account_type = 'renter')::int as approvals_customers,
       (select count(*) from public.verification_requests v join public.profiles p on p.id = v.user_id
         where v.status = 'pending' and p.account_type = 'owner')::int as approvals_hosts,
       (select count(*) from public.disputes d where d.status in ('open', 'under_review'))::int as disputes_open,
       (select count(*) from public.support_tickets t where t.status in ('open', 'pending'))::int as tickets_open
where (select private.has_admin_permission('analytics.read'));

-- 3. One row per host (empty unless the viewer has bookings.read) -----------------
create or replace view public.host_performance with (security_invoker = true) as
select m.id as owner_id, m.display_name, m.avatar_url, m.store_name, m.verification_label,
       m.account_status, m.account_label, m.account_tone,
       (select count(*) from public.listings l where l.owner_id = m.id and l.status = 'active')::int as live_listings,
       (select count(*) from public.listings l where l.owner_id = m.id and l.status in ('draft', 'paused'))::int as other_listings,
       (select count(*) from public.listings l
         where l.owner_id = m.id and l.status <> 'archived' and l.moderation_status = 'flagged')::int as flagged_listings,
       (select count(*) from public.bookings b where b.owner_id = m.id)::int as bookings_total,
       (select count(*) from public.bookings b where b.owner_id = m.id
         and b.status::text in ('requested', 'accepted', 'awaitingHandover', 'active', 'returnPending',
                                'inspectionPending', 'scheduled', 'inProgress', 'completionPending'))::int as open_bookings,
       (select count(*) from public.bookings b where b.owner_id = m.id and b.status = 'completed')::int as completed_bookings,
       coalesce((select sum(b.subtotal) from public.bookings b where b.owner_id = m.id and b.status = 'completed'), 0)::float8 as sales,
       coalesce((select sum(b.owner_commission) from public.bookings b where b.owner_id = m.id and b.status = 'completed'), 0)::float8 as commission,
       coalesce((select sum(b.subtotal - b.owner_commission) from public.bookings b
         where b.owner_id = m.id and b.status = 'completed'), 0)::float8 as host_earned,
       coalesce((select sum(b.owner_commission) from public.bookings b where b.owner_id = m.id
         and b.status::text in ('requested', 'accepted', 'awaitingHandover', 'active', 'returnPending',
                                'inspectionPending', 'scheduled', 'inProgress', 'completionPending')), 0)::float8 as pending_commission,
       coalesce((select sum(t.amount - coalesce(t.refunded_amount, 0)) from public.payment_transactions t
         where t.owner_id = m.id and t.status in ('succeeded', 'partially_refunded', 'refunded')), 0)::float8 as customers_paid,
       coalesce((select sum(coalesce(t.refunded_amount, 0)) from public.payment_transactions t where t.owner_id = m.id), 0)::float8 as refunded,
       (select max(b.created_at) from public.bookings b where b.owner_id = m.id) as last_booking_at
from public.member_cards m
where m.account_type = 'owner' and (select private.has_admin_permission('bookings.read'));

-- 4. Payments carry their booking's commission (new columns go last) ------------
create or replace view public.payment_cards with (security_invoker = true) as
select pt.id, pt.booking_id, coalesce(b.reference_code, '') as booking_ref, coalesce(l.title, '') as listing_title,
       pt.payer_id, coalesce(p.display_name, '') as payer_name, pt.owner_id, pt.provider, coalesce(pt.method_type, '') as method_type,
       pt.amount::float8 as amount, coalesce(pt.refunded_amount, 0)::float8 as refunded_amount, pt.currency,
       pt.status::text as status, public.status_label(pt.status::text) as status_label, public.status_tone(pt.status::text) as status_tone,
       pt.is_simulated, pt.paid_at, pt.created_at,
       coalesce(b.owner_commission, 0)::float8 as host_commission,
       coalesce(b.status::text, '') as booking_status
from public.payment_transactions pt
left join public.bookings b on b.id = pt.booking_id
left join public.listings l on l.id = b.listing_id
left join public.profiles p on p.id = pt.payer_id;

grant select on public.platform_summary, public.host_performance, public.payment_cards to authenticated;

-- #############################################################################
-- 24_full_app_v2_restored_features.sql
-- #############################################################################

-- 24_full_app_v2_restored_features.sql
-- Full App v2: data for the restored features.
--   1. Demo accounts cannot be deleted outside production (account-delete Edge Function).
--   2-5. Read models: unavailable days per listing for the next 180 days (availability calendar), weekly revenue per host and
--        weekly commission for Ovrino (charts), and performance per listing (top listings).

-- 1. Account deletion refuses demo accounts outside production.
CREATE OR REPLACE FUNCTION public.prepare_account_deletion(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  p          public.profiles;
  v_open     integer;
  v_history  boolean;
begin
  -- Demo accounts stay usable for every reviewer (staging and development).
  if private.current_environment() <> 'production'
     and exists (select 1 from public.profiles d where d.id = p_user_id and d.is_demo) then
    perform private.fail('DEMO_PROTECTED', 'Demo accounts cannot be deleted. Sign up with your own email to try account deletion.');
  end if;
  select * into p from public.profiles where id = p_user_id for update;
  if not found then
    return jsonb_build_object('hard_delete', true, 'kept_records', false);
  end if;
  if exists (select 1 from public.platform_admins a where a.user_id = p_user_id and a.is_active and a.revoked_at is null) then
    perform private.fail('ADMIN_ACCOUNT', 'Revoke the admin role before deleting this account.');
  end if;
  select count(*) into v_open from public.bookings b
  where (b.renter_id = p_user_id or b.owner_id = p_user_id)
    and private.booking_holds_stock(b.status, b.hold_expires_at);
  if v_open > 0 then
    perform private.fail('ACTIVE_BOOKINGS', format('Finish or cancel your %s open booking(s) before deleting your account.', v_open));
  end if;

  -- Owner content: drop listings that were never booked, archive the rest.
  delete from public.listings l
   where l.owner_id = p_user_id and not exists (select 1 from public.bookings b where b.listing_id = l.id);
  update public.listings set status = 'archived' where owner_id = p_user_id and status <> 'archived';
  update public.owner_storefronts
     set store_name = 'Closed store', description = '', logo_url = null, cover_url = null,
         service_area = '', is_published = false
   where owner_id = p_user_id;

  -- Personal data.
  delete from public.saved_listings where user_id = p_user_id;
  delete from public.payment_methods where user_id = p_user_id;
  delete from public.notifications where user_id = p_user_id;
  delete from private.payout_account_secrets s
   using public.owner_payout_accounts a
   where s.payout_account_id = a.id and a.owner_id = p_user_id;
  delete from public.owner_payout_accounts a
   where a.owner_id = p_user_id and not exists (select 1 from public.owner_payouts o where o.payout_account_id = a.id);
  update public.owner_payout_accounts set account_name = 'Deleted user', is_default = false where owner_id = p_user_id;
  update public.renter_profiles
     set email = null, phone = null, phone_verified_at = null, city = '', delivery_address = ''
   where user_id = p_user_id;
  update public.owner_profiles
     set email = null, phone = null, phone_verified_at = null, legal_name = '', registration_number = null, business_address = ''
   where user_id = p_user_id;
  update public.verification_requests
     set id_front_path = null, id_back_path = null, selfie_path = null, business_doc_path = null
   where user_id = p_user_id;
  update public.profiles
     set display_name = 'Deleted user', avatar_url = null, account_status = 'deactivated'
   where id = p_user_id;

  v_history := exists (select 1 from public.bookings b where b.renter_id = p_user_id or b.owner_id = p_user_id)
            or exists (select 1 from public.listings l where l.owner_id = p_user_id)
            or exists (select 1 from public.listing_reviews r where r.author_id = p_user_id)
            or exists (select 1 from public.disputes d where d.reporter_id = p_user_id)
            or exists (select 1 from public.owner_payouts o where o.owner_id = p_user_id);
  return jsonb_build_object('hard_delete', not v_history, 'kept_records', v_history);
end;
$function$;

-- 2. Days a listing cannot be booked (blocked by the host or fully booked), next 180 days.
create or replace view public.listing_unavailable_days with (security_invoker = true) as
select l.id::text || ':' || a.day::text as id, l.id as listing_id, a.day
from public.listings l
cross join lateral public.get_listing_availability(l.id, current_date, current_date + 179) a
where l.status <> 'archived' and a.available <= 0;

-- 3. Completed sales and commission per host per week (last 12 weeks; zero weeks included).
create or replace view public.host_weekly_revenue with (security_invoker = true) as
with weeks as (
  select generate_series(date_trunc('week', now()) - interval '11 weeks', date_trunc('week', now()), interval '1 week')::date as week_start
), done as (
  select b.owner_id, date_trunc('week', private.completed_at(b.id, b.updated_at))::date as week_start, b.subtotal, b.owner_commission
  from public.bookings b
  where b.status = 'completed'
)
select p.id::text || ':' || w.week_start::text as id, p.id as owner_id, w.week_start,
       count(d.owner_id)::int as bookings,
       coalesce(sum(d.subtotal), 0)::float8 as sales,
       coalesce(sum(d.owner_commission), 0)::float8 as commission,
       coalesce(sum(d.subtotal - d.owner_commission), 0)::float8 as host_earned
from public.profiles p
cross join weeks w
left join done d on d.owner_id = p.id and d.week_start = w.week_start
where p.account_type = 'owner'
group by p.id, w.week_start;

-- 4. Ovrino's commission per week (Master Admin only; last 12 weeks).
create or replace view public.platform_weekly_commission with (security_invoker = true) as
with weeks as (
  select generate_series(date_trunc('week', now()) - interval '11 weeks', date_trunc('week', now()), interval '1 week')::date as week_start
), done as (
  select date_trunc('week', private.completed_at(b.id, b.updated_at))::date as week_start, b.subtotal, b.owner_commission
  from public.bookings b
  where b.status = 'completed'
)
select w.week_start::text as id, w.week_start,
       count(d.week_start)::int as bookings,
       coalesce(sum(d.subtotal), 0)::float8 as sales,
       coalesce(sum(d.owner_commission), 0)::float8 as commission
from weeks w
left join done d on d.week_start = w.week_start
where (select private.has_admin_permission('analytics.read'))
group by w.week_start;

-- 5. Bookings, sales and commission per listing (hosts see their own; the admin sees all).
create or replace view public.host_listing_performance with (security_invoker = true) as
select l.id as listing_id, l.owner_id, l.title, coalesce(public.listing_cover(l.id), '') as cover_url, l.status::text as status,
       (select count(*) from public.bookings b where b.listing_id = l.id)::int as bookings_total,
       (select count(*) from public.bookings b where b.listing_id = l.id and b.status = 'completed')::int as completed,
       coalesce((select sum(b.subtotal) from public.bookings b where b.listing_id = l.id and b.status = 'completed'), 0)::float8 as sales,
       coalesce((select sum(b.owner_commission) from public.bookings b where b.listing_id = l.id and b.status = 'completed'), 0)::float8 as commission
from public.listings l
where l.status <> 'archived';

grant select on public.listing_unavailable_days, public.host_weekly_revenue, public.platform_weekly_commission,
  public.host_listing_performance to authenticated;

-- #############################################################################
-- 25_full_app_v2_documents_reviews_payouts.sql
-- #############################################################################

-- =============================================================================
-- Ovrino Full App v2 · 25 · Approval documents, reviews by host, automatic
--                           payouts with Master Admin oversight
-- -----------------------------------------------------------------------------
-- 1. verification_cards carries the four document paths, so the Master Admin
--    can open what a customer or host sent (photo, PDF or any other file).
-- 2. host_review_summary and listing_review_summary: reviews by host, then by
--    product (console only, reviews.moderate).
-- 3. Payouts are automatic (owner's decision, 2026-12-16):
--    * a host's share is held payout_hold_days (3) after the booking is
--      completed: the window for a problem report; an open dispute freezes it,
--    * then it is paid on the host's schedule (weekly on Mondays, monthly on
--      the 1st) by the daily job below; hosts can still cash out with
--      Pay me now,
--    * the Master Admin oversees: balances per host, Pay now, pause or resume
--      a host's payouts with a reason, and confirm or fail transfers that are
--      processing (live mode; demo payouts are paid at once and move no money).
-- Re-runnable.
-- =============================================================================

-- 1. Approval documents ---------------------------------------------------------
create or replace view public.verification_cards with (security_invoker = true) as
select v.id, v.user_id, coalesce(p.display_name, '') as user_name, coalesce(p.account_type::text, '') as account_type,
       v.kind::text as kind, coalesce(v.document_type, '') as document_type, v.status::text as status,
       public.status_label(v.status::text) as status_label, public.status_tone(v.status::text) as status_tone,
       coalesce(v.rejection_reason, '') as rejection_reason, v.contact_verified, v.is_simulated,
       v.submitted_at, v.reviewed_at, v.created_at,
       coalesce(v.id_front_path, '') as id_front_path, coalesce(v.id_back_path, '') as id_back_path,
       coalesce(v.selfie_path, '') as selfie_path, coalesce(v.business_doc_path, '') as business_doc_path
from public.verification_requests v
left join public.profiles p on p.id = v.user_id;

-- Business papers can be a PDF, a photo (iPhone HEIC included) or a Word file.
update storage.buckets
   set allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp', 'image/heic', 'image/heif', 'application/pdf',
                                  'application/msword',
                                  'application/vnd.openxmlformats-officedocument.wordprocessingml.document']
 where id = 'identity-documents';

-- 2. Reviews by host, then by product -------------------------------------------
create or replace view public.host_review_summary with (security_invoker = true) as
select s.owner_id, s.store_name, coalesce(p.display_name, '') as display_name, coalesce(p.avatar_url, '') as avatar_url,
       count(r.id)::int as reviews,
       count(r.id) filter (where not r.is_visible)::int as hidden,
       coalesce(round(avg(r.stars) filter (where r.is_visible), 1), 0)::float8 as rating,
       count(distinct r.listing_id)::int as products,
       max(r.created_at) as last_review_at
from public.owner_storefronts s
join public.profiles p on p.id = s.owner_id
left join public.listing_reviews r on r.owner_id = s.owner_id
where (select private.has_admin_permission('reviews.moderate'))
group by s.owner_id, s.store_name, p.display_name, p.avatar_url;

create or replace view public.listing_review_summary with (security_invoker = true) as
select l.id as listing_id, l.owner_id, l.title, coalesce(public.listing_cover(l.id), '') as cover_url,
       l.type::text as listing_type,
       count(r.id)::int as reviews,
       count(r.id) filter (where not r.is_visible)::int as hidden,
       coalesce(round(avg(r.stars) filter (where r.is_visible), 1), 0)::float8 as rating,
       max(r.created_at) as last_review_at
from public.listings l
join public.listing_reviews r on r.listing_id = l.id
where (select private.has_admin_permission('reviews.moderate'))
group by l.id, l.owner_id, l.title, l.type;

grant select on public.host_review_summary, public.listing_review_summary to authenticated;

-- 3. Automatic payouts ------------------------------------------------------------
-- A host's paused payouts. Private, so a host can never lift a pause.
create table if not exists private.payout_holds (
  owner_id  uuid primary key references public.profiles (id) on delete cascade,
  reason    text not null,
  paused_by uuid,
  paused_at timestamptz not null default now()
);
revoke all on private.payout_holds from public, anon, authenticated;

create or replace function private.payout_hold_info(p_owner uuid, out paused boolean, out reason text)
returns record
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from private.payout_holds h where h.owner_id = p_owner),
         coalesce((select h.reason from private.payout_holds h where h.owner_id = p_owner), '')
$$;

-- The next automatic payout day (Manila time), strictly after today.
create or replace function private.next_payout_date(p_schedule text)
returns date
language sql
stable
set search_path = ''
as $$
  select case p_schedule
    when 'weekly' then v.today + (8 - extract(isodow from v.today)::int)
    when 'monthly' then (date_trunc('month', v.today) + interval '1 month')::date
  end
  from (select (now() at time zone private.setting_text('timezone', 'Asia/Manila'))::date as today) v
$$;

-- A dispute window before money is ready (was 0).
update public.platform_settings set value = to_jsonb(3)
 where key = 'payout_hold_days' and value = to_jsonb(0);

-- One payout from the host's ready balance (Pay me now, the schedule, or the
-- admin's Pay now). Refused while Ovrino has paused the host's payouts.
create or replace function private.create_owner_payout(p_owner uuid, p_kind text, p_actor uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account public.owner_payout_accounts;
  v_amount  numeric(12, 2);
  v_id      uuid;
  v_sim     boolean := private.payment_mode() <> 'live';
  v_status  public.payout_status := case when private.payment_mode() <> 'live' then 'paid' else 'processing' end;
begin
  if exists (select 1 from private.payout_holds h where h.owner_id = p_owner) then
    perform private.fail('PAYOUTS_PAUSED', 'Payouts for this store are paused by Ovrino. Contact support to resume them.');
  end if;
  select * into v_account from public.owner_payout_accounts a where a.owner_id = p_owner and a.is_default;
  if not found then
    perform private.fail('NO_PAYOUT_ACCOUNT', 'Add a payout account first.');
  end if;
  -- One payout at a time per owner.
  perform 1 from public.owner_earnings e
   where e.owner_id = p_owner and e.payout_id is null and e.status in ('pending', 'available')
   for update;
  -- Ready = past its hold and not tied to an open dispute (the same rule as
  -- owner_payout_amounts).
  select coalesce(sum(e.net), 0) into v_amount
    from public.owner_earnings e
   where e.owner_id = p_owner and e.payout_id is null
     and (e.status = 'available' or (e.status = 'pending' and coalesce(e.available_at, now()) <= now()))
     and not exists (select 1 from public.disputes d
                     where d.booking_id = e.booking_id and d.status in ('open', 'under_review'));
  if v_amount <= 0 then
    perform private.fail('NOTHING_TO_PAY', 'There is nothing ready to cash out yet.');
  end if;
  insert into public.owner_payouts (owner_id, payout_account_id, amount, status, kind, provider, is_simulated,
                                    scheduled_for, paid_at, created_by, period_end,
                                    account_label, account_name, channel)
  values (p_owner, v_account.id, v_amount, v_status, p_kind, case when v_sim then 'demo' end, v_sim,
          current_date, case when v_sim then now() end, p_actor, current_date,
          private.payout_account_label(v_account), v_account.account_name, v_account.channel)
  returning id into v_id;
  update public.owner_earnings e
     set status = 'paid_out', payout_id = v_id
   where e.owner_id = p_owner and e.payout_id is null
     and (e.status = 'available' or (e.status = 'pending' and coalesce(e.available_at, now()) <= now()))
     and not exists (select 1 from public.disputes d
                     where d.booking_id = e.booking_id and d.status in ('open', 'under_review'));
  perform private.notify(p_owner, 'payout', case when v_sim then 'Payout sent (simulated)' else 'Payout on its way' end,
    format('%s to %s%s.', 'PHP ' || to_char(v_amount, 'FM999,999,990.00'), private.payout_account_label(v_account),
           case when v_sim then '. Sample payout, no money moved' else '' end),
    'payout', v_id::text);
  return jsonb_build_object('payout_id', v_id, 'amount', v_amount, 'status', v_status, 'kind', p_kind,
                            'is_simulated', v_sim, 'account', private.payout_account_label(v_account),
                            'reference', private.payout_reference(v_id));
end;
$$;

-- Weekly hosts are paid on Mondays, monthly hosts on the 1st (Manila time).
create or replace function private.run_scheduled_payouts()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := (now() at time zone private.setting_text('timezone', 'Asia/Manila'))::date;
  v_owner record;
  v_count integer := 0;
begin
  for v_owner in
    select p.user_id, p.payout_schedule
      from public.owner_profiles p
     where ((p.payout_schedule = 'weekly' and extract(isodow from v_today) = 1)
         or (p.payout_schedule = 'monthly' and extract(day from v_today) = 1))
       and not exists (select 1 from private.payout_holds h where h.owner_id = p.user_id)
  loop
    begin
      perform private.create_owner_payout(v_owner.user_id, v_owner.payout_schedule, null);
      v_count := v_count + 1;
    exception when others then
      null; -- nothing ready or no account: skip this owner
    end;
  end loop;
  return v_count;
end;
$$;

-- The daily payout job: release held money, then pay the hosts due today.
create or replace function private.payouts_daily()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return jsonb_build_object('released', private.release_available_earnings(),
                            'paid', private.run_scheduled_payouts());
end;
$$;

-- Master Admin: pay a host's ready balance now.
create or replace function public.admin_pay_host_now(p_owner_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  perform private.require_admin('payouts.manage');
  v_result := private.create_owner_payout(p_owner_id, 'admin', (select auth.uid()));
  perform private.log_admin_action('payouts.pay_now', 'owner', p_owner_id::text, null, v_result, null);
  return v_result;
end;
$$;

-- Master Admin: pause (with a reason the host sees) or resume a host's payouts.
create or replace function public.admin_set_host_payouts(p_owner_id uuid, p_paused boolean, p_reason text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := left(btrim(coalesce(p_reason, '')), 300);
begin
  perform private.require_admin('payouts.manage');
  if not exists (select 1 from public.owner_profiles o where o.user_id = p_owner_id) then
    perform private.fail('NOT_FOUND', 'Host not found.');
  end if;
  if p_paused then
    if v_reason = '' then
      perform private.fail('REASON_REQUIRED', 'Write why payouts are paused. The host sees it.');
    end if;
    insert into private.payout_holds (owner_id, reason, paused_by)
    values (p_owner_id, v_reason, (select auth.uid()))
    on conflict (owner_id) do update set reason = excluded.reason, paused_by = excluded.paused_by, paused_at = now();
    perform private.notify(p_owner_id, 'payout', 'Payouts paused',
      format('Ovrino paused your payouts: %s Your earnings stay safe in your balance.', v_reason), 'payout', null);
  else
    if not exists (select 1 from private.payout_holds h where h.owner_id = p_owner_id) then
      return jsonb_build_object('paused', false);
    end if;
    delete from private.payout_holds where owner_id = p_owner_id;
    perform private.notify(p_owner_id, 'payout', 'Payouts resumed', 'Your payouts are back on schedule.', 'payout', null);
  end if;
  perform private.log_admin_action(case when p_paused then 'payouts.pause' else 'payouts.resume' end, 'owner',
    p_owner_id::text, null, jsonb_build_object('paused', p_paused), nullif(v_reason, ''));
  return jsonb_build_object('paused', p_paused);
end;
$$;

-- Master Admin: confirm (paid, with the transfer reference) or fail a payout
-- that is processing. A failed payout returns the money to the host's balance.
create or replace function public.admin_update_payout(p_payout_id uuid, p_status text, p_note text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  p      public.owner_payouts;
  v_note text := left(btrim(coalesce(p_note, '')), 300);
begin
  perform private.require_admin('payouts.manage');
  select * into p from public.owner_payouts where id = p_payout_id for update;
  if not found then
    perform private.fail('NOT_FOUND', 'Payout not found.');
  end if;
  if p.status <> 'processing' then
    perform private.fail('NOT_PROCESSING', 'Only a payout that is processing can be confirmed or failed.');
  end if;
  if p_status = 'paid' then
    update public.owner_payouts
       set status = 'paid', paid_at = now(), provider_ref = coalesce(nullif(v_note, ''), provider_ref)
     where id = p.id;
    perform private.notify(p.owner_id, 'payout', 'Payout sent',
      format('PHP %s is on its way to %s.', to_char(p.amount, 'FM999,999,990.00'), coalesce(p.account_label, 'your account')),
      'payout', p.id::text);
  elsif p_status = 'failed' then
    if v_note = '' then
      perform private.fail('REASON_REQUIRED', 'Write what went wrong. The host sees it.');
    end if;
    update public.owner_payouts set status = 'failed', failure_message = v_note where id = p.id;
    update public.owner_earnings set status = 'available', payout_id = null where payout_id = p.id;
    perform private.notify(p.owner_id, 'payout', 'Payout failed',
      format('Your payout of PHP %s could not be sent: %s The money is back in your balance.',
             to_char(p.amount, 'FM999,999,990.00'), v_note), 'payout', p.id::text);
  else
    perform private.fail('INVALID_INPUT', 'Choose paid or failed.');
  end if;
  perform private.log_admin_action('payouts.' || p_status, 'payout', p.id::text, null,
    jsonb_build_object('amount', p.amount, 'owner_id', p.owner_id), nullif(v_note, ''));
  return jsonb_build_object('payout_id', p.id, 'status', p_status);
end;
$$;

-- Each host's payout picture: the console sees every host, a host sees itself.
create or replace view public.host_payout_balances with (security_invoker = true) as
select s.owner_id, s.store_name, coalesce(p.display_name, '') as display_name, coalesce(p.avatar_url, '') as avatar_url,
       coalesce(o.payout_schedule, 'manual') as schedule,
       case coalesce(o.payout_schedule, 'manual')
         when 'weekly' then 'Every Monday'
         when 'monthly' then 'On the 1st of each month'
         else 'Only when the host asks'
       end as schedule_label,
       exists (select 1 from public.owner_payout_accounts x where x.owner_id = s.owner_id and x.is_default) as has_account,
       coalesce((select private.payout_account_label(x) from public.owner_payout_accounts x
                  where x.owner_id = s.owner_id and x.is_default limit 1), '') as account_label,
       h.paused, h.reason as paused_reason,
       amt.ready::float8 as ready, amt.on_hold::float8 as on_hold,
       coalesce(pp.processing, 0)::float8 as processing,
       coalesce(pp.paid_this_month, 0)::float8 as paid_this_month,
       coalesce(pp.paid_total, 0)::float8 as paid_total,
       pp.last_paid_at,
       case when h.paused then null else private.next_payout_date(o.payout_schedule) end as next_payout_on
from public.owner_storefronts s
join public.profiles p on p.id = s.owner_id
left join public.owner_profiles o on o.user_id = s.owner_id
cross join lateral private.payout_hold_info(s.owner_id) h
cross join lateral private.owner_payout_amounts(s.owner_id) amt
left join lateral (
  select sum(x.amount) filter (where x.status = 'processing') as processing,
         sum(x.amount) filter (where x.status = 'paid'
                                 and x.paid_at >= date_trunc('month', now() at time zone 'Asia/Manila') at time zone 'Asia/Manila') as paid_this_month,
         sum(x.amount) filter (where x.status = 'paid') as paid_total,
         max(x.paid_at) filter (where x.status = 'paid') as last_paid_at
  from public.owner_payouts x
  where x.owner_id = s.owner_id
) pp on true
where (select private.has_admin_permission('payouts.manage')) or s.owner_id = (select auth.uid());

grant select on public.host_payout_balances to authenticated;

revoke all on function private.payout_hold_info(uuid), private.next_payout_date(text), private.payouts_daily() from public, anon;
grant execute on function private.payout_hold_info(uuid), private.next_payout_date(text) to authenticated;
grant execute on function private.owner_payout_amounts(uuid) to authenticated;
revoke all on function public.admin_pay_host_now(uuid), public.admin_set_host_payouts(uuid, boolean, text),
  public.admin_update_payout(uuid, text, text) from public, anon;
grant execute on function public.admin_pay_host_now(uuid), public.admin_set_host_payouts(uuid, boolean, text),
  public.admin_update_payout(uuid, text, text) to authenticated;

-- The daily payout job (00:15 Manila = 16:15 UTC), after the demo job.
create extension if not exists pg_cron with schema pg_catalog;
select cron.schedule('ovrino-payouts-daily', '15 16 * * *', 'select private.payouts_daily()');

-- #############################################################################
-- 27_full_app_v2_roles_support_treasury.sql (demo parts left out)
-- #############################################################################

-- =============================================================================
-- Ovrino Full App v2 · 27 · Console roles, support desk (chats and calls),
--                           company revenue withdrawals (treasury)
-- -----------------------------------------------------------------------------
-- 1. One demo account per console role (staging only), and my_admin_access:
--    the signed-in staff member's role and permissions, which the app uses to
--    show only the sections that role may open. The database still checks
--    every permission itself (has_admin_permission), hiding is not security.
--      owner@ovrino.demo      Super admin (the company owner: everything,
--                             platform settings, team, revenue withdrawals)
--      admin@ovrino.demo      Operations (people, approvals, listings,
--                             bookings, disputes, support)
--      finance@ovrino.demo    Finance (payments, refunds, payouts, revenue)
--      support@ovrino.demo    Support agent (support desk inbox, calls,
--                             bookings and disputes)
--      moderator@ovrino.demo  Content moderator (listings, stores, reviews)
-- 2. Support desk: tickets get a chat thread (support_messages), call logs
--    (support_calls), an assigned agent, priority, a callback phone and read
--    markers on both sides. Customers and hosts chat with support and ask for
--    a call from Help center; agents answer from the console inbox and log
--    calls (the demo call is simulated; the real line is the phone dialer).
-- 3. Treasury: Ovrino's own earnings (the commission on completed bookings)
--    are withdrawn to the company's account (bank or Stripe), monthly or on
--    demand by the super admin. Demo withdrawals move no money; with
--    payment_mode = live a withdrawal stays processing until it is confirmed
--    (or a payout provider, for example the platform-withdraw Edge Function
--    with Stripe, completes it).
-- 4. The daily demo job keeps a few support tickets open and withdraws last
--    month's commission on the 5th.
-- Re-runnable.
-- =============================================================================

-- 1. Roles -------------------------------------------------------------------------
-- (Staging demo data left out of the buyer installer.)

-- The signed-in staff member's role and permissions (one row, or none).
create or replace view public.my_admin_access as
select a.user_id,
       a.role::text as role,
       case a.role
         when 'super_admin' then 'Super admin'
         when 'operations_admin' then 'Operations'
         when 'finance_admin' then 'Finance'
         when 'support_agent' then 'Support agent'
         when 'content_moderator' then 'Content moderator'
       end as role_label,
       coalesce((select array_agg(distinct ap.permission order by ap.permission)
                   from public.admin_permissions ap
                  where ap.role = a.role or a.role = 'super_admin'), '{}'::text[]) as permissions
from public.platform_admins a
where a.user_id = (select auth.uid()) and a.is_active and a.revoked_at is null;
grant select on public.my_admin_access to authenticated;

-- The team with what each role may do (console: admins.manage).
create or replace view public.team_overview as
select a.user_id, coalesce(p.display_name, '') as display_name, coalesce(p.avatar_url, '') as avatar_url,
       coalesce(u.email, '') as email, a.role::text as role,
       case a.role
         when 'super_admin' then 'Super admin'
         when 'operations_admin' then 'Operations'
         when 'finance_admin' then 'Finance'
         when 'support_agent' then 'Support agent'
         when 'content_moderator' then 'Content moderator'
       end as role_label,
       a.is_active and a.revoked_at is null as is_active, a.granted_at,
       coalesce((select count(*) from public.admin_audit_logs l where l.admin_id = a.user_id), 0)::int as actions,
       (select max(l.created_at) from public.admin_audit_logs l where l.admin_id = a.user_id) as last_action_at,
       p.is_demo
from public.platform_admins a
join auth.users u on u.id = a.user_id
left join public.profiles p on p.id = a.user_id
where (select private.has_admin_permission('admins.manage'));
grant select on public.team_overview to authenticated;

-- 2. Support desk ----------------------------------------------------------------------
alter table public.support_tickets
  add column if not exists assigned_to uuid references public.profiles (id) on delete set null,
  add column if not exists priority text not null default 'normal',
  add column if not exists channel text not null default 'chat',
  add column if not exists phone text,
  add column if not exists last_message_at timestamptz,
  add column if not exists user_last_read_at timestamptz,
  add column if not exists agent_last_read_at timestamptz,
  add column if not exists is_simulated boolean not null default false;
do $c$
begin
  if not exists (select 1 from pg_constraint where conname = 'support_tickets_priority_check') then
    alter table public.support_tickets add constraint support_tickets_priority_check check (priority in ('low', 'normal', 'high', 'urgent'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'support_tickets_channel_check') then
    alter table public.support_tickets add constraint support_tickets_channel_check check (channel in ('chat', 'call', 'email'));
  end if;
end
$c$;

create table if not exists public.support_messages (
  id          uuid primary key default gen_random_uuid(),
  ticket_id   uuid not null references public.support_tickets (id) on delete cascade,
  sender_id   uuid references public.profiles (id) on delete set null,
  sender_role text not null check (sender_role in ('user', 'agent', 'system')),
  body        text not null check (char_length(body) between 1 and 2000),
  created_at  timestamptz not null default now()
);
create index if not exists support_messages_ticket_idx on public.support_messages (ticket_id, created_at);

create table if not exists public.support_calls (
  id               uuid primary key default gen_random_uuid(),
  ticket_id        uuid not null references public.support_tickets (id) on delete cascade,
  agent_id         uuid references public.profiles (id) on delete set null,
  user_id          uuid references public.profiles (id) on delete set null,
  direction        text not null default 'outbound' check (direction in ('outbound', 'inbound')),
  outcome          text not null default 'in_progress' check (outcome in ('in_progress', 'completed', 'no_answer', 'declined', 'voicemail')),
  started_at       timestamptz not null default now(),
  ended_at         timestamptz,
  duration_seconds integer not null default 0,
  notes            text not null default '',
  is_simulated     boolean not null default true,
  created_at       timestamptz not null default now()
);
create index if not exists support_calls_ticket_idx on public.support_calls (ticket_id, started_at);

alter table public.support_messages enable row level security;
alter table public.support_calls enable row level security;
drop policy if exists "support messages read" on public.support_messages;
create policy "support messages read" on public.support_messages for select to authenticated
  using (exists (select 1 from public.support_tickets t where t.id = ticket_id and t.user_id = (select auth.uid()))
         or (select private.has_admin_permission('support.manage')));
drop policy if exists "support calls read" on public.support_calls;
create policy "support calls read" on public.support_calls for select to authenticated
  using (user_id = (select auth.uid()) or (select private.has_admin_permission('support.manage')));
grant select on public.support_messages, public.support_calls to authenticated;
revoke insert, update, delete on public.support_messages, public.support_calls from anon, authenticated;

-- A new ticket's first message starts its thread.
create or replace function private.support_ticket_thread()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from public.support_messages m where m.ticket_id = new.id) then
    insert into public.support_messages (ticket_id, sender_id, sender_role, body, created_at)
    values (new.id, new.user_id, 'user', left(coalesce(nullif(btrim(new.message), ''), new.topic), 2000), new.created_at);
  end if;
  update public.support_tickets
     set last_message_at = coalesce(last_message_at, new.created_at), user_last_read_at = coalesce(user_last_read_at, new.created_at)
   where id = new.id;
  return null;
end;
$$;
drop trigger if exists support_ticket_thread on public.support_tickets;
create trigger support_ticket_thread after insert on public.support_tickets
  for each row execute function private.support_ticket_thread();

-- A phone number for a member (support agents call it; the view only shows rows
-- the reader may see).
create or replace function private.member_phone(p_user uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select nullif(r.phone, '') from public.renter_profiles r where r.user_id = p_user),
                  (select nullif(o.phone, '') from public.owner_profiles o where o.user_id = p_user), '')
$$;
grant execute on function private.member_phone(uuid) to authenticated;

create or replace view public.support_threads with (security_invoker = true) as
select t.id, t.user_id, coalesce(p.display_name, '') as user_name, coalesce(p.avatar_url, '') as user_avatar,
       coalesce(p.account_type::text, '') as account_type,
       case p.account_type when 'owner' then 'Host' when 'renter' then 'Customer' else 'Member' end as account_label,
       coalesce(s.store_name, '') as store_name,
       t.topic, t.message as first_message, t.status::text as status,
       case t.status when 'open' then 'Open' when 'pending' then 'Waiting on member' when 'resolved' then 'Resolved' else 'Closed' end as status_label,
       case t.status when 'open' then 'warning' when 'pending' then 'info' when 'resolved' then 'success' else 'neutral' end as status_tone,
       t.priority, t.channel,
       coalesce(nullif(t.phone, ''), private.member_phone(t.user_id)) as phone,
       t.assigned_to, coalesce(ap.display_name, '') as agent_name, coalesce(ap.avatar_url, '') as agent_avatar,
       t.booking_id, coalesce(b.reference_code, '') as booking_ref,
       coalesce(lm.body, t.message) as last_message, coalesce(lm.sender_role, 'user') as last_sender,
       coalesce(t.last_message_at, t.created_at) as last_message_at,
       (select count(*) from public.support_messages m
         where m.ticket_id = t.id and m.sender_role = 'user' and m.created_at > coalesce(t.agent_last_read_at, 'epoch'))::int as unread_for_agent,
       (select count(*) from public.support_messages m
         where m.ticket_id = t.id and m.sender_role <> 'user' and m.created_at > coalesce(t.user_last_read_at, 'epoch'))::int as unread_for_user,
       (select count(*) from public.support_messages m where m.ticket_id = t.id)::int as messages,
       (select count(*) from public.support_calls c where c.ticket_id = t.id)::int as calls,
       t.admin_notes, t.created_at, t.updated_at
from public.support_tickets t
join public.profiles p on p.id = t.user_id
left join public.owner_storefronts s on s.owner_id = t.user_id
left join public.profiles ap on ap.id = t.assigned_to
left join public.bookings b on b.id = t.booking_id
left join lateral (select m.body, m.sender_role from public.support_messages m
                    where m.ticket_id = t.id order by m.created_at desc limit 1) lm on true;

create or replace view public.support_message_cards with (security_invoker = true) as
select m.id, m.ticket_id, m.sender_id, m.sender_role,
       case when m.sender_role = 'system' then 'Ovrino' else coalesce(p.display_name, 'Ovrino Support') end as sender_name,
       coalesce(p.avatar_url, '') as sender_avatar, m.body, m.created_at
from public.support_messages m
left join public.profiles p on p.id = m.sender_id;

create or replace view public.support_call_cards with (security_invoker = true) as
select c.id, c.ticket_id, c.agent_id, coalesce(a.display_name, '') as agent_name, c.user_id, c.direction, c.outcome,
       case c.outcome when 'completed' then 'Completed' when 'no_answer' then 'No answer' when 'declined' then 'Declined'
                      when 'voicemail' then 'Voicemail' else 'In progress' end as outcome_label,
       case c.outcome when 'completed' then 'success' when 'in_progress' then 'info' else 'warning' end as outcome_tone,
       c.started_at, c.ended_at, c.duration_seconds,
       lpad((c.duration_seconds / 60)::text, 2, '0') || ':' || lpad((c.duration_seconds % 60)::text, 2, '0') as duration_text,
       c.notes, c.is_simulated
from public.support_calls c
left join public.profiles a on a.id = c.agent_id;

grant select on public.support_threads, public.support_message_cards, public.support_call_cards to authenticated;

-- Who is writing: the ticket's member ('user') or a support agent ('agent').
create or replace function private.support_side(p_ticket public.support_tickets)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case when p_ticket.user_id = (select auth.uid()) then 'user'
              when (select private.has_admin_permission('support.manage')) then 'agent' end
$$;

create or replace function public.send_support_message(p_ticket_id uuid, p_body text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  t      public.support_tickets;
  v_side text;
  v_body text := left(btrim(coalesce(p_body, '')), 2000);
begin
  select * into t from public.support_tickets where id = p_ticket_id for update;
  if not found then
    perform private.fail('NOT_FOUND', 'This support request was not found.');
  end if;
  v_side := private.support_side(t);
  if v_side is null then
    perform private.fail('NOT_ALLOWED', 'Only the member and the support team can write here.');
  end if;
  if v_body = '' then
    perform private.fail('INVALID_INPUT', 'Write a message first.');
  end if;
  insert into public.support_messages (ticket_id, sender_id, sender_role, body) values (t.id, (select auth.uid()), v_side, v_body);
  if v_side = 'agent' then
    update public.support_tickets
       set last_message_at = now(), agent_last_read_at = now(), status = 'pending',
           assigned_to = coalesce(assigned_to, (select auth.uid()))
     where id = t.id;
    perform private.notify(t.user_id, 'support', 'Ovrino Support replied', left(v_body, 140), 'support', t.id::text);
  else
    update public.support_tickets
       set last_message_at = now(), user_last_read_at = now(), status = 'open'
     where id = t.id;
  end if;
  return jsonb_build_object('status', case when v_side = 'agent' then 'pending' else 'open' end);
end;
$$;

create or replace function public.mark_support_read(p_ticket_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  t public.support_tickets;
  v_side text;
begin
  select * into t from public.support_tickets where id = p_ticket_id;
  if not found then
    return jsonb_build_object('status', 'missing');
  end if;
  v_side := private.support_side(t);
  if v_side = 'user' then
    update public.support_tickets set user_last_read_at = now() where id = t.id;
  elsif v_side = 'agent' then
    update public.support_tickets set agent_last_read_at = now() where id = t.id;
  end if;
  return jsonb_build_object('status', coalesce(v_side, 'none'));
end;
$$;

-- The member asks for a call back on a number.
create or replace function public.request_support_call(p_ticket_id uuid, p_phone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  t       public.support_tickets;
  v_phone text := btrim(coalesce(p_phone, ''));
begin
  select * into t from public.support_tickets where id = p_ticket_id for update;
  if not found or t.user_id <> (select auth.uid()) then
    perform private.fail('NOT_FOUND', 'This support request was not found.');
  end if;
  if v_phone !~ '^\+?[0-9 ()-]{7,20}$' then
    perform private.fail('INVALID_INPUT', 'Enter a phone number, for example +63 917 000 0000.');
  end if;
  update public.support_tickets
     set phone = v_phone, channel = 'call', status = 'open', last_message_at = now(), user_last_read_at = now()
   where id = t.id;
  insert into public.support_messages (ticket_id, sender_id, sender_role, body)
  values (t.id, null, 'system', format('Call back requested on %s.', v_phone));
  return jsonb_build_object('status', 'open');
end;
$$;

-- Agent: start a call (the call screen), then end it with an outcome.
create or replace function public.admin_start_support_call(p_ticket_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  t public.support_tickets;
  v_uid uuid := (select auth.uid());
begin
  perform private.require_admin('support.manage');
  select * into t from public.support_tickets where id = p_ticket_id for update;
  if not found then
    perform private.fail('NOT_FOUND', 'This support request was not found.');
  end if;
  -- One call at a time per agent and ticket.
  update public.support_calls set outcome = 'no_answer', ended_at = now()
   where ticket_id = t.id and agent_id = v_uid and outcome = 'in_progress';
  insert into public.support_calls (ticket_id, agent_id, user_id, direction, outcome, is_simulated)
  values (t.id, v_uid, t.user_id, 'outbound', 'in_progress', private.payment_mode() <> 'live');
  update public.support_tickets set assigned_to = coalesce(assigned_to, v_uid), agent_last_read_at = now() where id = t.id;
  return jsonb_build_object('status', 'in_progress');
end;
$$;

create or replace function public.admin_end_support_call(p_ticket_id uuid, p_outcome text, p_notes text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c     public.support_calls;
  v_uid uuid := (select auth.uid());
  v_sec integer;
begin
  perform private.require_admin('support.manage');
  if p_outcome not in ('completed', 'no_answer', 'declined', 'voicemail') then
    perform private.fail('INVALID_INPUT', 'Choose how the call ended.');
  end if;
  select * into c from public.support_calls
   where ticket_id = p_ticket_id and agent_id = v_uid and outcome = 'in_progress'
   order by started_at desc limit 1 for update;
  if not found then
    perform private.fail('NOT_FOUND', 'There is no call in progress on this request.');
  end if;
  v_sec := case when p_outcome = 'completed' then greatest(extract(epoch from now() - c.started_at)::int, 1) else 0 end;
  update public.support_calls
     set outcome = p_outcome, ended_at = now(), duration_seconds = v_sec, notes = left(btrim(coalesce(p_notes, '')), 500)
   where id = c.id;
  insert into public.support_messages (ticket_id, sender_id, sender_role, body)
  values (p_ticket_id, v_uid, 'system',
          case p_outcome
            when 'completed' then format('Call with Ovrino Support, %s min %s s.', v_sec / 60, v_sec % 60)
            when 'no_answer' then 'Ovrino Support tried to call. No answer.'
            when 'voicemail' then 'Ovrino Support left a voicemail.'
            else 'The call was declined.'
          end);
  update public.support_tickets set last_message_at = now(), agent_last_read_at = now() where id = p_ticket_id;
  return jsonb_build_object('status', p_outcome);
end;
$$;

-- Agent: take a ticket (or hand it to another agent).
create or replace function public.admin_assign_ticket(p_ticket_id uuid, p_agent_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_agent uuid := coalesce(p_agent_id, (select auth.uid()));
begin
  perform private.require_admin('support.manage');
  update public.support_tickets set assigned_to = v_agent where id = p_ticket_id;
  if not found then
    perform private.fail('NOT_FOUND', 'This support request was not found.');
  end if;
  return jsonb_build_object('status', 'assigned');
end;
$$;

revoke all on function public.send_support_message(uuid, text), public.mark_support_read(uuid),
  public.request_support_call(uuid, text), public.admin_start_support_call(uuid),
  public.admin_end_support_call(uuid, text, text), public.admin_assign_ticket(uuid, uuid) from public, anon;
grant execute on function public.send_support_message(uuid, text), public.mark_support_read(uuid),
  public.request_support_call(uuid, text), public.admin_start_support_call(uuid),
  public.admin_end_support_call(uuid, text, text), public.admin_assign_ticket(uuid, uuid) to authenticated;
revoke all on function private.support_side(public.support_tickets) from public, anon;
grant execute on function private.support_side(public.support_tickets) to authenticated;

-- 3. Treasury: Ovrino's earnings to the company account ---------------------------------
create table if not exists public.platform_payout_accounts (
  id                uuid primary key default gen_random_uuid(),
  provider          text not null check (provider in ('stripe', 'bank', 'gcash', 'maya', 'paymongo', 'xendit')),
  label             text not null check (char_length(label) between 2 and 80),
  account_name      text not null check (char_length(account_name) between 2 and 120),
  account_last4     text not null default '' check (account_last4 ~ '^[0-9]{0,4}$'),
  stripe_account_id text check (stripe_account_id is null or stripe_account_id ~ '^acct_[A-Za-z0-9]+$'),
  schedule          text not null default 'monthly' check (schedule in ('manual', 'monthly')),
  is_default        boolean not null default true,
  created_by        uuid,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

create table if not exists public.platform_withdrawals (
  id              uuid primary key default gen_random_uuid(),
  amount          numeric(14, 2) not null check (amount > 0),
  currency        text not null default 'PHP',
  status          public.payout_status not null,
  provider        text not null,
  provider_ref    text,
  account_label   text not null,
  requested_by    uuid,
  note            text,
  is_simulated    boolean not null default true,
  period_start    date,
  period_end      date,
  created_at      timestamptz not null default now(),
  paid_at         timestamptz,
  failure_message text
);

alter table public.platform_payout_accounts enable row level security;
alter table public.platform_withdrawals enable row level security;
drop policy if exists "treasury accounts read" on public.platform_payout_accounts;
create policy "treasury accounts read" on public.platform_payout_accounts for select to authenticated
  using ((select private.has_admin_permission('payments.read')));
drop policy if exists "treasury withdrawals read" on public.platform_withdrawals;
create policy "treasury withdrawals read" on public.platform_withdrawals for select to authenticated
  using ((select private.has_admin_permission('payments.read')));
grant select on public.platform_payout_accounts, public.platform_withdrawals to authenticated;
revoke insert, update, delete on public.platform_payout_accounts, public.platform_withdrawals from anon, authenticated;

create or replace function private.platform_account_label(a public.platform_payout_accounts)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when a.provider = 'stripe' then 'Stripe · ' || coalesce(a.stripe_account_id, a.account_name)
              else a.label || case when a.account_last4 <> '' then ' •••• ' || a.account_last4 else '' end end
$$;

-- Ovrino's earned revenue: commission (and any customer fee) on completed bookings.
create or replace function private.platform_earned(p_until timestamptz default now())
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(b.owner_commission + b.renter_fee), 0)
    from public.bookings b
   where b.status = 'completed' and private.completed_at(b.id, b.updated_at) <= p_until
$$;

create or replace view public.platform_treasury with (security_invoker = true) as
select 1 as id,
       e.earned::float8 as earned,
       coalesce((select sum(w.amount) from public.platform_withdrawals w where w.status = 'paid'), 0)::float8 as withdrawn,
       coalesce((select sum(w.amount) from public.platform_withdrawals w where w.status = 'processing'), 0)::float8 as processing,
       (e.earned - coalesce((select sum(w.amount) from public.platform_withdrawals w where w.status in ('paid', 'processing')), 0))::float8 as available,
       coalesce((select sum(b.owner_commission + b.renter_fee) from public.bookings b
                  where b.status = 'completed'
                    and private.completed_at(b.id, b.updated_at) >= date_trunc('month', now() at time zone 'Asia/Manila') at time zone 'Asia/Manila'), 0)::float8 as earned_this_month,
       (select max(w.paid_at) from public.platform_withdrawals w where w.status = 'paid') as last_paid_at,
       a.r is not null as has_account,
       coalesce(private.platform_account_label(a.r), '') as account_label,
       coalesce((a.r).provider, '') as provider,
       coalesce((a.r).schedule, 'manual') as schedule,
       case when a.r is null then null when (a.r).schedule = 'monthly'
            then ((date_trunc('month', now() at time zone 'Asia/Manila') + interval '1 month')::date + 4) end as next_withdrawal_on
from (select private.platform_earned() as earned) e
left join lateral (select x as r from public.platform_payout_accounts x where x.is_default order by x.created_at desc limit 1) a on true
where (select private.has_admin_permission('payments.read'));

create or replace view public.platform_withdrawal_cards with (security_invoker = true) as
select w.id, w.amount::float8 as amount, w.currency, w.status::text as status,
       public.status_label(w.status::text) as status_label, public.status_tone(w.status::text) as status_tone,
       w.provider, coalesce(w.provider_ref, '') as provider_ref, w.account_label,
       coalesce(p.display_name, 'Automatic') as requested_by_name, coalesce(w.note, '') as note,
       w.is_simulated, w.period_start, w.period_end, w.created_at, w.paid_at
from public.platform_withdrawals w
left join public.profiles p on p.id = w.requested_by;

grant select on public.platform_treasury, public.platform_withdrawal_cards to authenticated;

-- Super admin: the company account money is withdrawn to.
create or replace function public.admin_save_company_account(p_provider text, p_label text, p_account_name text,
                                                             p_last4 text, p_stripe_account text, p_schedule text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  perform private.require_admin('settings.update');
  update public.platform_payout_accounts set is_default = false where is_default;
  insert into public.platform_payout_accounts (provider, label, account_name, account_last4, stripe_account_id, schedule, created_by)
  values (lower(btrim(p_provider)), btrim(p_label), btrim(p_account_name), btrim(coalesce(p_last4, '')),
          nullif(btrim(coalesce(p_stripe_account, '')), ''), coalesce(nullif(btrim(p_schedule), ''), 'manual'), (select auth.uid()))
  returning id into v_id;
  perform private.log_admin_action('treasury.account', 'platform', v_id::text, null,
    jsonb_build_object('provider', p_provider, 'label', p_label), null);
  return jsonb_build_object('status', 'saved');
exception when check_violation then
  perform private.fail('INVALID_INPUT', 'Check the account details: a provider, a name, the last 4 digits, or a Stripe account (acct_...).');
end;
$$;

-- Super admin: withdraw Ovrino's available earnings to the company account.
create or replace function private.create_platform_withdrawal(p_amount numeric, p_actor uuid, p_note text,
                                                               p_from date default null, p_to date default null,
                                                               p_at timestamptz default now())
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  a        public.platform_payout_accounts;
  v_avail  numeric;
  v_amount numeric(14, 2) := round(coalesce(p_amount, 0), 2);
  v_sim    boolean := private.payment_mode() <> 'live';
  v_id     uuid;
begin
  select * into a from public.platform_payout_accounts where is_default order by created_at desc limit 1;
  if not found then
    perform private.fail('NO_PAYOUT_ACCOUNT', 'Add the company account first.');
  end if;
  v_avail := private.platform_earned(p_at)
           - coalesce((select sum(w.amount) from public.platform_withdrawals w where w.status in ('paid', 'processing')), 0);
  if v_amount <= 0 or v_amount > v_avail then
    perform private.fail('NOT_ENOUGH', format('You can withdraw up to PHP %s.', to_char(greatest(v_avail, 0), 'FM999,999,990.00')));
  end if;
  insert into public.platform_withdrawals (amount, status, provider, provider_ref, account_label, requested_by, note, is_simulated,
                                           period_start, period_end, created_at, paid_at)
  values (v_amount, case when v_sim then 'paid' else 'processing' end::public.payout_status, a.provider,
          case when v_sim then 'SIM-' || upper(substr(md5(random()::text), 1, 8)) end,
          private.platform_account_label(a), p_actor, nullif(btrim(coalesce(p_note, '')), ''), v_sim,
          p_from, p_to, p_at, case when v_sim then p_at end)
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.admin_withdraw_revenue(p_amount numeric, p_note text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  perform private.require_admin('settings.update');
  v_id := private.create_platform_withdrawal(p_amount, (select auth.uid()), p_note);
  perform private.log_admin_action('treasury.withdraw', 'platform', v_id::text, null,
    jsonb_build_object('amount', p_amount), nullif(btrim(coalesce(p_note, '')), ''));
  return jsonb_build_object('status', (select status::text from public.platform_withdrawals where id = v_id));
end;
$$;

-- Super admin: confirm or fail a withdrawal that is processing (live mode).
create or replace function public.admin_update_withdrawal(p_withdrawal_id uuid, p_status text, p_note text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_admin('settings.update');
  if p_status not in ('paid', 'failed') then
    perform private.fail('INVALID_INPUT', 'Choose paid or failed.');
  end if;
  update public.platform_withdrawals
     set status = p_status::public.payout_status,
         paid_at = case when p_status = 'paid' then now() end,
         provider_ref = case when p_status = 'paid' then coalesce(nullif(btrim(p_note), ''), provider_ref) else provider_ref end,
         failure_message = case when p_status = 'failed' then nullif(btrim(p_note), '') end
   where id = p_withdrawal_id and status = 'processing';
  if not found then
    perform private.fail('NOT_PROCESSING', 'Only a withdrawal that is processing can be confirmed or failed.');
  end if;
  perform private.log_admin_action('treasury.' || p_status, 'platform', p_withdrawal_id::text, null, null, nullif(btrim(p_note), ''));
  return jsonb_build_object('status', p_status);
end;
$$;

revoke all on function public.admin_save_company_account(text, text, text, text, text, text),
  public.admin_withdraw_revenue(numeric, text), public.admin_update_withdrawal(uuid, text, text) from public, anon;
grant execute on function public.admin_save_company_account(text, text, text, text, text, text),
  public.admin_withdraw_revenue(numeric, text), public.admin_update_withdrawal(uuid, text, text) to authenticated;
revoke all on function private.create_platform_withdrawal(numeric, uuid, text, date, date, timestamptz),
  private.platform_earned(timestamptz) from public, anon, authenticated;
grant execute on function private.platform_account_label(public.platform_payout_accounts) to authenticated;
grant execute on function private.platform_earned(timestamptz) to authenticated;

-- (Staging demo data left out of the buyer installer.)

-- #############################################################################
-- 28_full_app_v2_moderator_listings.sql
-- #############################################################################

-- 28: Content moderators see Listings grouped by host.
--
-- host_performance returned rows only to staff with bookings.read, so the
-- content moderator's Listings page (hosts with their live, draft and flagged
-- product counts) was empty. Hosts now show to listings.moderate as well. The
-- booking and money columns are 0 (last_booking_at null) unless the viewer
-- also has bookings.read, so a moderator never sees sales or commission.
-- Same columns and types as before (no app schema change). Re-runnable.

create or replace view public.host_performance with (security_invoker = true) as
select
  m.id as owner_id,
  m.display_name,
  m.avatar_url,
  m.store_name,
  m.verification_label,
  m.account_status,
  m.account_label,
  m.account_tone,
  (select count(*) from public.listings l
    where l.owner_id = m.id and l.status = 'active'::listing_status)::integer as live_listings,
  (select count(*) from public.listings l
    where l.owner_id = m.id and l.status = any (array['draft'::listing_status, 'paused'::listing_status]))::integer as other_listings,
  (select count(*) from public.listings l
    where l.owner_id = m.id and l.status <> 'archived'::listing_status
      and l.moderation_status = 'flagged'::moderation_status)::integer as flagged_listings,
  case when (select private.has_admin_permission('bookings.read')) then
    (select count(*) from public.bookings b where b.owner_id = m.id)
  else 0 end::integer as bookings_total,
  case when (select private.has_admin_permission('bookings.read')) then
    (select count(*) from public.bookings b
      where b.owner_id = m.id and b.status::text = any (array['requested', 'accepted', 'awaitingHandover', 'active',
        'returnPending', 'inspectionPending', 'scheduled', 'inProgress', 'completionPending']))
  else 0 end::integer as open_bookings,
  case when (select private.has_admin_permission('bookings.read')) then
    (select count(*) from public.bookings b where b.owner_id = m.id and b.status = 'completed'::booking_status)
  else 0 end::integer as completed_bookings,
  case when (select private.has_admin_permission('bookings.read')) then
    coalesce((select sum(b.subtotal) from public.bookings b
      where b.owner_id = m.id and b.status = 'completed'::booking_status), 0)
  else 0 end::double precision as sales,
  case when (select private.has_admin_permission('bookings.read')) then
    coalesce((select sum(b.owner_commission) from public.bookings b
      where b.owner_id = m.id and b.status = 'completed'::booking_status), 0)
  else 0 end::double precision as commission,
  case when (select private.has_admin_permission('bookings.read')) then
    coalesce((select sum(b.subtotal - b.owner_commission) from public.bookings b
      where b.owner_id = m.id and b.status = 'completed'::booking_status), 0)
  else 0 end::double precision as host_earned,
  case when (select private.has_admin_permission('bookings.read')) then
    coalesce((select sum(b.owner_commission) from public.bookings b
      where b.owner_id = m.id and b.status::text = any (array['requested', 'accepted', 'awaitingHandover', 'active',
        'returnPending', 'inspectionPending', 'scheduled', 'inProgress', 'completionPending'])), 0)
  else 0 end::double precision as pending_commission,
  case when (select private.has_admin_permission('bookings.read')) then
    coalesce((select sum(t.amount - coalesce(t.refunded_amount, 0)) from public.payment_transactions t
      where t.owner_id = m.id
        and t.status = any (array['succeeded'::payment_status, 'partially_refunded'::payment_status, 'refunded'::payment_status])), 0)
  else 0 end::double precision as customers_paid,
  case when (select private.has_admin_permission('bookings.read')) then
    coalesce((select sum(coalesce(t.refunded_amount, 0)) from public.payment_transactions t where t.owner_id = m.id), 0)
  else 0 end::double precision as refunded,
  case when (select private.has_admin_permission('bookings.read')) then
    (select max(b.created_at) from public.bookings b where b.owner_id = m.id)
  end as last_booking_at
from public.member_cards m
where m.account_type = 'owner'
  and ((select private.has_admin_permission('bookings.read'))
    or (select private.has_admin_permission('listings.moderate')));

comment on view public.host_performance is
  'Hosts with their product counts (staff with bookings.read or listings.moderate), and their bookings, sales, '
  'commission and payments (bookings.read only; 0 otherwise).';

-- #############################################################################
-- 29_full_app_v2_support_about_rentals.sql (demo parts left out)
-- #############################################################################

-- 29: Support conversations are about a rental.
--
-- A customer or a host writes to Ovrino Support because something about a
-- rental needs resolving, so:
--   1. a member can attach only their own booking (as customer or host) to a
--      request;
--   2. the eight demo conversations are rental problems, each linked to one of
--      the member's real bookings and quoting its reference, item and dates;
--   3. the demo conversations are regenerated once with those links (staging
--      demo data only: simulated tickets, their messages and calls);
--   4. text that file 27 stored with UTF-8 read as Windows-1252 ("â€¢" for
--      "•" in the company account label) is repaired.
-- Apply as UTF-8. Re-runnable.

-- 1. Requests link only the member's own booking -------------------------------------------
drop policy if exists "support_tickets: create own" on public.support_tickets;
create policy "support_tickets: create own" on public.support_tickets
  for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and (select private.is_active_user())
    and (booking_id is null or exists (
      select 1 from public.bookings b
       where b.id = booking_id
         and (b.renter_id = (select auth.uid()) or b.owner_id = (select auth.uid()))))
  );

-- (Staging demo data left out of the buyer installer.)

-- 4. Text stored as UTF-8 read as Windows-1252 (file 27) ------------------------------------
create or replace function private.platform_account_label(a public.platform_payout_accounts)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when a.provider = 'stripe' then 'Stripe · ' || coalesce(a.stripe_account_id, a.account_name)
              else a.label || case when a.account_last4 <> '' then ' •••• ' || a.account_last4 else '' end end
$$;
update public.platform_withdrawals
   set account_label = convert_from(convert_to(account_label, 'WIN1252'), 'UTF8')
 where account_label ~ '(â€|â‚|Ã|Â)';

-- #############################################################################
-- 30_full_app_v2_treasury_account_fix.sql
-- #############################################################################

-- 30: Ovrino earnings showed "Company account: Not set up yet" for a company
-- account that exists.
--
-- platform_treasury tested the whole account row with `a.r is not null`. In
-- Postgres a row value is NOT NULL only when every one of its columns is filled,
-- and a bank or GCash account has no Stripe account id (and the demo account no
-- created_by), so has_account was false for every non-Stripe account. The view
-- now tests the row's id. Same columns and types. Apply as UTF-8. Re-runnable.

create or replace view public.platform_treasury with (security_invoker = true) as
select 1 as id,
       e.earned::float8 as earned,
       coalesce((select sum(w.amount) from public.platform_withdrawals w where w.status = 'paid'), 0)::float8 as withdrawn,
       coalesce((select sum(w.amount) from public.platform_withdrawals w where w.status = 'processing'), 0)::float8 as processing,
       (e.earned - coalesce((select sum(w.amount) from public.platform_withdrawals w where w.status in ('paid', 'processing')), 0))::float8 as available,
       coalesce((select sum(b.owner_commission + b.renter_fee) from public.bookings b
                  where b.status = 'completed'
                    and private.completed_at(b.id, b.updated_at) >= date_trunc('month', now() at time zone 'Asia/Manila') at time zone 'Asia/Manila'), 0)::float8 as earned_this_month,
       (select max(w.paid_at) from public.platform_withdrawals w where w.status = 'paid') as last_paid_at,
       (a.r).id is not null as has_account,
       coalesce(private.platform_account_label(a.r), '') as account_label,
       coalesce((a.r).provider, '') as provider,
       coalesce((a.r).schedule, 'manual') as schedule,
       case when (a.r).id is null then null when (a.r).schedule = 'monthly'
            then ((date_trunc('month', now() at time zone 'Asia/Manila') + interval '1 month')::date + 4) end as next_withdrawal_on
from (select private.platform_earned() as earned) e
left join lateral (select x as r from public.platform_payout_accounts x where x.is_default order by x.created_at desc limit 1) a on true
where (select private.has_admin_permission('payments.read'));

grant select on public.platform_treasury to authenticated;

-- #############################################################################
-- 31_full_app_v2_stripe_ready.sql
-- #############################################################################

-- 31: Stripe, ready for the buyer's own Stripe account.
--
-- Customer payments: the Stripe adapter (supabase/functions/_shared/payments/
-- stripe.ts) plugs into the existing live payment flow (payments-initiate,
-- payments-webhook, payments-status, refunds); the database needs no change for it.
--
-- Company withdrawals (Ovrino earnings): when the company account is Stripe and
-- payments are live, the platform-withdraw Edge Function sends a real Stripe
-- payout for the withdrawal admin_withdraw_revenue records, and Stripe's payout
-- webhooks settle it. For that:
--   * admin_withdraw_revenue also returns the new withdrawal (id, provider, amount);
--   * record_platform_payout_result marks a processing withdrawal paid or failed
--     (service role only: the webhook and the Edge Function).
-- Apply as UTF-8. Re-runnable.

create or replace function public.admin_withdraw_revenue(p_amount numeric, p_note text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  w    public.platform_withdrawals;
begin
  perform private.require_admin('settings.update');
  v_id := private.create_platform_withdrawal(p_amount, (select auth.uid()), p_note);
  perform private.log_admin_action('treasury.withdraw', 'platform', v_id::text, null,
    jsonb_build_object('amount', p_amount), nullif(btrim(coalesce(p_note, '')), ''));
  select * into w from public.platform_withdrawals where id = v_id;
  return jsonb_build_object('status', w.status::text, 'withdrawal_id', w.id, 'provider', w.provider, 'amount', w.amount);
end;
$$;

create or replace function public.record_platform_payout_result(p_provider_ref text, p_status text, p_message text default null,
                                                                  p_withdrawal_id uuid default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_status not in ('paid', 'failed') then
    raise exception 'status must be paid or failed';
  end if;
  update public.platform_withdrawals
     set status = p_status::public.payout_status,
         paid_at = case when p_status = 'paid' then now() end,
         failure_message = case when p_status = 'failed' then left(coalesce(nullif(btrim(p_message), ''), 'The payout did not go through.'), 300) end
   where status = 'processing'
     and ((p_withdrawal_id is not null and id = p_withdrawal_id)
       or (p_withdrawal_id is null and p_provider_ref is not null and provider_ref = p_provider_ref));
  return found;
end;
$$;

revoke all on function public.admin_withdraw_revenue(numeric, text) from public, anon;
grant execute on function public.admin_withdraw_revenue(numeric, text) to authenticated;
revoke all on function public.record_platform_payout_result(text, text, text, uuid) from public, anon, authenticated;
grant execute on function public.record_platform_payout_result(text, text, text, uuid) to service_role;

-- #############################################################################
-- 32_full_app_v2_realistic_inventory.sql
-- #############################################################################

-- 32: Realistic inventory: items, places and services.
--
-- How a rental business really works, and what the app now follows:
--   * An ITEM (goods: cameras, gowns, tables) has a stock: how many identical
--     units the host rents out, 1 to 50. A customer books one or more units, up
--     to what is still free on every day of the rental.
--   * A PLACE (a venue: a function hall, a studio) is booked whole: one booking
--     per day, so its stock is always 1. A host with two halls lists each one
--     (its own photos, size and price).
--   * A SERVICE (a photographer, a DJ, a makeup artist) is booked once per day:
--     that day is the provider's.
-- The database already capped services at one booking per day and items at
-- their stock. This adds the place rule (categories marked is_place, today
-- Venues), keeps places and services at a stock of 1, refuses a quantity above
-- 1 for them with a clear reason, and teaches the price quote the free stock,
-- so checkout can say "Only 2 left on those dates" before anyone pays.
-- Apply as UTF-8. Re-runnable.

-- 1. Which categories are places ------------------------------------------------------------
alter table public.categories add column if not exists is_place boolean not null default false;
update public.categories set is_place = true where slug = 'venues' and not is_place;
comment on column public.categories.is_place is
  'Listings in this category are places (venues): booked whole, one booking per day, stock 1.';

-- 2. A listing's kind ------------------------------------------------------------------------
create or replace function private.listing_kind(p_type public.listing_type, p_category uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case when p_type = 'service' then 'service'
              when exists (select 1 from public.categories c where c.id = p_category and c.is_place) then 'place'
              else 'item' end;
$$;
revoke all on function private.listing_kind(public.listing_type, uuid) from public, anon, authenticated;

-- 3. Places and services hold one unit ------------------------------------------------------
create or replace function private.listings_one_unit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if private.listing_kind(new.type, new.category_id) <> 'item' then
    new.quantity_total := 1;
  end if;
  return new;
end;
$$;
drop trigger if exists listings_one_unit on public.listings;
create trigger listings_one_unit before insert or update of type, category_id, quantity_total on public.listings
  for each row execute function private.listings_one_unit();
update public.listings set quantity_total = 1
 where quantity_total <> 1 and private.listing_kind(type, category_id) <> 'item';

-- 4. Bookings: places and services, one per day and quantity 1 ------------------------------
create or replace function private.bookings_enforce_capacity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_type     public.listing_type;
  v_category uuid;
  v_kind     text;
  v_total    integer;
  v_capacity integer;
  v_cap_day  integer;
  v_used     integer;
  v_day      date;
begin
  if not private.booking_holds_stock(new.status, new.hold_expires_at) then
    return new;
  end if;
  if tg_op = 'UPDATE'
     and private.booking_holds_stock(old.status, old.hold_expires_at)
     and new.listing_id = old.listing_id
     and new.start_date = old.start_date and new.end_date = old.end_date
     and new.quantity <= old.quantity then
    return new;  -- footprint unchanged and already validated
  end if;

  -- Serializes every reservation of this listing until the transaction ends.
  select l.type, l.category_id, l.quantity_total into v_type, v_category, v_total
  from public.listings l where l.id = new.listing_id
  for update;
  -- A place is booked whole and a service once: one booking per day, quantity 1.
  v_kind := private.listing_kind(v_type, v_category);
  if v_kind <> 'item' and new.quantity <> 1 then
    perform private.fail('ONE_PER_DAY', case when v_kind = 'place'
      then 'A place is booked whole: one booking per day, quantity 1.'
      else 'A service is booked once per day, quantity 1.' end);
  end if;
  v_capacity := case when v_kind = 'item' then v_total else 1 end;

  for v_day in select g::date from generate_series(new.start_date, new.end_date, interval '1 day') as g loop
    select coalesce(min(a.available_quantity), v_capacity) into v_cap_day
    from public.listing_availability a
    where a.listing_id = new.listing_id and a.kind = 'blocked'
      and a.start_date <= v_day and a.end_date >= v_day;
    v_cap_day := least(v_cap_day, v_capacity);

    select coalesce(sum(b.quantity), 0) into v_used
    from public.bookings b
    where b.listing_id = new.listing_id
      and b.id <> new.id
      and b.start_date <= v_day and b.end_date >= v_day
      and private.booking_holds_stock(b.status, b.hold_expires_at);

    if v_used + new.quantity > v_cap_day then
      perform private.fail('NOT_AVAILABLE', case when v_kind = 'item'
        then format('Only %s left on %s. Choose fewer units or other dates.', greatest(v_cap_day - v_used, 0), to_char(v_day, 'Mon DD'))
        else format('%s is already booked. Choose another day.', to_char(v_day, 'Mon DD')) end);
    end if;
  end loop;
  return new;
end;
$function$;

-- 5. The price quote knows the kind and the free stock --------------------------------------
create or replace function public.quote_booking(p_listing_id uuid, p_start_date date, p_end_date date default null,
                                                p_quantity integer default 1, p_fulfillment text default 'Pickup')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_listing  public.listings;
  v_terms    public.booking_terms;
  v_kind     text;
  v_start    date := p_start_date;
  v_end      date := coalesce(p_end_date, p_start_date);
  v_qty      integer;
  v_units    integer;
  v_min      integer;
  v_avail    integer;
  v_subtotal numeric;
  v_fee      numeric;
  v_delivery numeric;
  v_deposit  numeric;
begin
  select * into v_listing from public.listings where id = p_listing_id;
  if not found or (v_listing.status <> 'active' and v_listing.owner_id is distinct from (select auth.uid())) then
    perform private.fail('LISTING_UNAVAILABLE', 'This listing is not available for booking.');
  end if;
  if v_start is null then
    perform private.fail('INVALID_DATES', 'Pick a start date.');
  end if;
  v_kind := private.listing_kind(v_listing.type, v_listing.category_id);
  if v_kind = 'service' then
    v_end := v_start;
  end if;
  -- Items: as many units as asked. Places and services: one per day.
  v_qty := case when v_kind = 'item' then greatest(coalesce(p_quantity, 1), 1) else 1 end;
  if v_end < v_start then
    perform private.fail('INVALID_DATES', 'Pick a return day on or after the start day.');
  end if;

  -- What is still free on every day of the stay (the fewest free on any day).
  select coalesce(min(a.available), 0) into v_avail
    from public.get_listing_availability(v_listing.id, v_start, v_end) a;
  if v_avail <= 0 then
    perform private.fail('NOT_AVAILABLE', case when v_kind = 'item'
      then 'Nothing is free on those dates. Choose other dates.'
      else 'Those dates are already booked. Choose other dates.' end);
  end if;
  if v_qty > v_avail then
    perform private.fail('NOT_ENOUGH_UNITS', format('Only %s left on those dates. Choose %s or fewer.', v_avail, v_avail));
  end if;

  select * into v_terms from public.booking_terms where id = v_listing.terms_id;
  v_units    := case when v_kind = 'service' then 1 else v_end - v_start + 1 end;
  v_min      := coalesce(v_terms.minimum_duration, 1);
  v_subtotal := case when v_kind = 'service' then v_listing.base_price
                     else v_listing.base_price * v_units * v_qty end;
  v_fee      := round(v_subtotal * private.setting_numeric('renter_fee_rate', 0.05), 0);
  v_delivery := case when p_fulfillment = 'Delivery'
                     then coalesce(v_listing.delivery_fee, private.setting_numeric('delivery_fee', 150)) else 0 end;
  v_deposit  := case when v_kind = 'service' then v_listing.deposit_amount
                     else v_listing.deposit_amount * v_qty end;

  return jsonb_build_object(
    'listing_id',      v_listing.id,
    'kind',            v_kind,
    'start_date',      v_start,
    'end_date',        v_end,
    'units',           v_units,
    'quantity',        v_qty,
    'stock',           case when v_kind = 'item' then v_listing.quantity_total else 1 end,
    'available_units', v_avail,
    'unit_price',      v_listing.base_price,
    'subtotal',        v_subtotal,
    'service_fee',     v_fee,
    'delivery_fee',    v_delivery,
    'deposit',         v_deposit,
    'total_due',       v_subtotal + v_fee + v_delivery + v_deposit,
    'currency',        private.setting_text('currency', 'PHP'),
    'minimum_days',    v_min,
    'meets_minimum',   v_listing.type <> 'physical' or v_units >= v_min,
    'summary',         case v_kind
                         when 'service' then '1 session'
                         when 'place' then format('%s day%s, the whole place', v_units, case when v_units = 1 then '' else 's' end)
                         else format('%s day%s x %s unit%s', v_units, case when v_units = 1 then '' else 's' end,
                                     v_qty, case when v_qty = 1 then '' else 's' end) end);
end;
$function$;

-- 6. The app reads each listing's kind ------------------------------------------------------
create or replace view public.market_listings with (security_invoker = true) as
select l.id,
       l.owner_id,
       l.type::text as listing_type,
       l.category_id,
       c.name as category_name,
       c.slug as category_slug,
       coalesce(pc.slug, c.slug) as section_slug,
       l.title,
       l.description,
       coalesce(l.condition, ''::text) as condition,
       l.base_price::double precision as base_price,
       l.pricing_unit,
       l.deposit_amount::double precision as deposit_amount,
       l.delivery_fee::double precision as delivery_fee,
       l.quantity_total,
       coalesce(l.location_label, ''::text) as location_label,
       l.delivery_methods,
       coalesce(l.rating_average, 0::numeric)::double precision as rating_average,
       coalesce(l.review_count, 0) as review_count,
       l.status::text as status,
       public.status_label(l.status::text) as status_label,
       public.status_tone(l.status::text) as status_tone,
       l.moderation_status::text as moderation_status,
       l.terms_id,
       public.listing_cover(l.id) as cover_url,
       coalesce(s.store_name, ''::text) as store_name,
       coalesce(s.logo_url, ''::text) as store_logo_url,
       l.published_at,
       l.created_at,
       l.updated_at,
       case when l.type = 'service' then 'service' when c.is_place then 'place' else 'item' end as listing_kind
  from public.listings l
  join public.categories c on c.id = l.category_id
  left join public.categories pc on pc.id = c.parent_id
  left join public.owner_storefronts s on s.owner_id = l.owner_id;

-- 7. Categories for the listing editor, by kind ---------------------------------------------
create or replace view public.category_options with (security_invoker = true) as
select c.id,
       c.slug,
       c.name,
       coalesce(c.icon_name, '') as icon_name,
       c.sort_order,
       case when c.kind::text = 'service' then 'service' when c.is_place then 'place' else 'item' end as listing_kind
  from public.categories c
 where c.is_active
   and not exists (select 1 from public.categories ch where ch.parent_id = c.id and ch.is_active);
comment on view public.category_options is 'Active leaf categories with the kind of listing they hold: item, place or service.';

grant select on public.market_listings, public.category_options to anon, authenticated;

-- #############################################################################
-- 33_full_app_v2_team_invitations.sql
-- #############################################################################

-- 33: The admin team grows by email invitation; super admins only in the database.
--
-- Before: a super admin searched any user, picked a role and granted it. One
-- wrong tap (or a hijacked super admin session) made anyone staff.
-- Now:
--   * A super admin invites an EMAIL with a role. The Edge Function team-invite
--     records it here and emails a one-time code (Brevo or Resend with the
--     buyer's key; in demo mode the console shows the code instead).
--   * Access starts only when the person signs in with that same email AND
--     enters the code. The code is stored as a hash, expires after 7 days and
--     locks after 5 wrong tries. (Email sign-up confirmation is off on staging,
--     so the code is what proves the person owns the inbox.)
--   * Super admins cannot be created, changed or removed by any app or API
--     request, whatever key it carries (even the service key): only direct
--     database sessions (the SQL Editor) can. Use public.add_super_admin and
--     public.remove_super_admin there.
--   * admin_grant_role is no longer callable from the app or the API.
-- Apply as UTF-8. Re-runnable.

-- 1. Super admins: database only -------------------------------------------------------------
-- API requests reach Postgres as the 'authenticator' session (PostgREST), the
-- Auth server as 'supabase_auth_admin'; the SQL Editor is the database owner.
create or replace function private.platform_admins_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if private.is_owner_session() then
    return coalesce(new, old);
  end if;
  if tg_op = 'DELETE' then
    -- Deleting the person's account (Supabase Auth) removes their grant with it.
    if old.role = 'super_admin' and session_user <> 'supabase_auth_admin' then
      perform private.fail('SUPER_ADMIN_SQL_ONLY', 'Super admins are added and removed in the database only.');
    end if;
    return old;
  end if;
  if new.role = 'super_admin' or (tg_op = 'UPDATE' and old.role = 'super_admin') then
    perform private.fail('SUPER_ADMIN_SQL_ONLY', 'Super admins are added and removed in the database only.');
  end if;
  return new;
end;
$$;
drop trigger if exists platform_admins_guard on public.platform_admins;
create trigger platform_admins_guard before insert or update or delete on public.platform_admins
  for each row execute function private.platform_admins_guard();

-- SQL Editor: make an existing account a super admin.
--   select public.add_super_admin('owner@yourcompany.com');
create or replace function public.add_super_admin(p_email text, p_require_mfa boolean default false)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_user  uuid;
begin
  if not private.is_owner_session() then
    perform private.fail('NOT_ALLOWED', 'Run this only from the Supabase SQL Editor.');
  end if;
  select u.id into v_user from auth.users u where lower(u.email) = v_email and u.deleted_at is null;
  if v_user is null then
    perform private.fail('NOT_FOUND', 'No account with that email. The person signs up in the app first (or add them in Authentication > Users).');
  end if;
  insert into public.platform_admins (user_id, role, is_active, require_mfa, notes)
  values (v_user, 'super_admin', true, p_require_mfa, 'Super admin added in the SQL Editor')
  on conflict (user_id) do update
    set role = 'super_admin', is_active = true, revoked_at = null, require_mfa = excluded.require_mfa,
        notes = excluded.notes, updated_at = now();
  perform private.log_admin_action('admins.add_super_admin', 'user', v_user::text, null,
    jsonb_build_object('role', 'super_admin', 'require_mfa', p_require_mfa), 'SQL Editor');
  return format('%s is now a super admin.', v_email);
end;
$$;

-- SQL Editor: take super admin away (at least one stays).
--   select public.remove_super_admin('former@yourcompany.com', 'Left the company');
create or replace function public.remove_super_admin(p_email text, p_reason text default 'Removed in the SQL Editor')
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_user  uuid;
begin
  if not private.is_owner_session() then
    perform private.fail('NOT_ALLOWED', 'Run this only from the Supabase SQL Editor.');
  end if;
  select a.user_id into v_user
    from public.platform_admins a join auth.users u on u.id = a.user_id
   where lower(u.email) = v_email and a.role = 'super_admin' and a.is_active and a.revoked_at is null;
  if v_user is null then
    perform private.fail('NOT_FOUND', 'That email is not an active super admin.');
  end if;
  if (select count(*) from public.platform_admins where role = 'super_admin' and is_active and revoked_at is null) <= 1 then
    perform private.fail('LAST_SUPER_ADMIN', 'Add another super admin first: at least one must stay.');
  end if;
  update public.platform_admins set is_active = false, revoked_at = now(), updated_at = now() where user_id = v_user;
  perform private.log_admin_action('admins.remove_super_admin', 'user', v_user::text, jsonb_build_object('role', 'super_admin'), null,
    left(coalesce(nullif(btrim(p_reason), ''), 'Removed in the SQL Editor'), 1000));
  return format('%s is no longer a super admin.', v_email);
end;
$$;

revoke all on function public.add_super_admin(text, boolean) from public, anon, authenticated, service_role;
revoke all on function public.remove_super_admin(text, text) from public, anon, authenticated, service_role;

-- 2. Roles are no longer granted from the app ------------------------------------------------
-- Team members join by invitation (below). admin_grant_role stays for the SQL Editor only.
revoke execute on function public.admin_grant_role(uuid, public.admin_role, boolean) from public, anon, authenticated, service_role;

-- Removing access: never a super admin from the app (the guard refuses it too).
create or replace function public.admin_revoke_role(p_user_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_reason text := private.require_reason(p_reason);
  v_row public.platform_admins;
begin
  perform private.require_admin('admins.manage');
  select * into v_row from public.platform_admins where user_id = p_user_id for update;
  if not found then perform private.fail('NOT_FOUND', 'That user is not an admin.'); end if;
  if v_row.role = 'super_admin' and not private.is_owner_session() then
    perform private.fail('SUPER_ADMIN_SQL_ONLY', 'Super admins are removed in the database only (public.remove_super_admin).');
  end if;
  if v_row.role = 'super_admin'
     and (select count(*) from public.platform_admins where role = 'super_admin' and is_active and revoked_at is null) <= 1 then
    perform private.fail('LAST_SUPER_ADMIN', 'You cannot revoke the last active super admin.');
  end if;
  update public.platform_admins set is_active = false, revoked_at = now() where user_id = p_user_id;
  perform private.log_admin_action('admins.revoke', 'user', p_user_id::text, jsonb_build_object('role', v_row.role), null, v_reason);
  return jsonb_build_object('user_id', p_user_id, 'revoked', true);
end;
$$;

-- 3. Invitations ------------------------------------------------------------------------------
create table if not exists public.admin_invitations (
  id              uuid primary key default gen_random_uuid(),
  email           text not null check (email = lower(btrim(email)) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' and char_length(email) <= 254),
  role            public.admin_role not null check (role <> 'super_admin'),
  code_hash       text not null,
  status          text not null default 'pending' check (status in ('pending', 'accepted', 'revoked')),
  delivery        text not null default 'demo' check (delivery in ('email', 'demo')),
  invited_by      uuid references auth.users (id) on delete set null,
  send_count      integer not null default 1,
  sent_at         timestamptz not null default now(),
  expires_at      timestamptz not null default now() + interval '7 days',
  failed_attempts integer not null default 0,
  accepted_by     uuid references auth.users (id) on delete set null,
  accepted_at     timestamptz,
  revoked_at      timestamptz,
  created_at      timestamptz not null default now()
);
create unique index if not exists admin_invitations_one_open on public.admin_invitations (email) where status = 'pending';
create index if not exists admin_invitations_created_idx on public.admin_invitations (created_at desc);
alter table public.admin_invitations enable row level security;
comment on table public.admin_invitations is
  'Admin team invitations by email. Only a hash of the one-time code is kept. Written only by the functions below.';

drop policy if exists admin_invitations_read on public.admin_invitations;
create policy admin_invitations_read on public.admin_invitations for select to authenticated
  using ((select private.has_admin_permission('admins.manage')));
-- No insert, update or delete policies: invitations change only through the functions below.

-- One-time code: 8 characters without look-alikes (no 0, O, 1 or I), shown as XXXX-XXXX.
create or replace function private.invite_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_bytes bytea := extensions.gen_random_bytes(8);
  v_code  text := '';
begin
  for i in 0..7 loop
    v_code := v_code || substr(v_alphabet, (get_byte(v_bytes, i) % 32) + 1, 1);
  end loop;
  return substr(v_code, 1, 4) || '-' || substr(v_code, 5, 4);
end;
$$;

-- The stored form: SHA-256 of the code without spaces or dashes, any case.
create or replace function private.invite_hash(p_code text)
returns text
language sql
immutable
set search_path = ''
as $$
  select encode(extensions.digest(upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g')), 'sha256'), 'hex')
$$;

create or replace function private.admin_role_label(p_role public.admin_role)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_role
           when 'super_admin' then 'Super admin'
           when 'operations_admin' then 'Operations'
           when 'finance_admin' then 'Finance'
           when 'support_agent' then 'Support agent'
           when 'content_moderator' then 'Content moderator'
         end
$$;

-- What the inviting super admin (and the email) needs; the code is here only
-- for the team-invite function, which emails it (or shows it in demo mode).
create or replace function private.invitation_reply(p_inv public.admin_invitations, p_code text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'status', 'sent',
    'invitation_id', p_inv.id,
    'email', p_inv.email,
    'role', p_inv.role,
    'role_label', private.admin_role_label(p_inv.role),
    'delivery', p_inv.delivery,
    'invite_code', p_code,
    'expires_at', p_inv.expires_at,
    'invited_by_name', coalesce((select nullif(btrim(p.display_name), '') from public.profiles p where p.id = p_inv.invited_by), 'The Ovrino team'))
$$;

create or replace function private.require_not_on_team(p_email text)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.platform_admins a join auth.users u on u.id = a.user_id
              where lower(u.email) = p_email and a.is_active and a.revoked_at is null) then
    perform private.fail('ALREADY_ON_TEAM', 'This email already belongs to a team member.');
  end if;
end;
$$;

revoke all on function private.invite_code() from public, anon, authenticated;
revoke all on function private.invite_hash(text) from public, anon, authenticated;
revoke all on function private.invitation_reply(public.admin_invitations, text) from public, anon, authenticated;
revoke all on function private.require_not_on_team(text) from public, anon, authenticated;

-- Invite (super admin). p_delivery: 'email' when the function will email the code, 'demo' when not.
create or replace function public.admin_invite_member(p_email text, p_role text, p_delivery text default 'demo')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_code  text;
  v_inv   public.admin_invitations;
begin
  perform private.require_admin('admins.manage');
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or char_length(v_email) > 254 then
    perform private.fail('INVALID_EMAIL', 'Enter a valid email address.');
  end if;
  if p_role = 'super_admin' then
    perform private.fail('SUPER_ADMIN_SQL_ONLY', 'Super admins are added in the database only, never by invitation.');
  end if;
  if coalesce(p_role, '') not in ('operations_admin', 'finance_admin', 'support_agent', 'content_moderator') then
    perform private.fail('INVALID_ROLE', 'Pick a role for the new team member.');
  end if;
  perform private.require_not_on_team(v_email);

  -- One open invitation per email: a new one replaces the old one.
  update public.admin_invitations set status = 'revoked', revoked_at = now() where email = v_email and status = 'pending';
  v_code := private.invite_code();
  insert into public.admin_invitations (email, role, code_hash, delivery, invited_by)
  values (v_email, p_role::public.admin_role, private.invite_hash(v_code),
          case when p_delivery = 'email' then 'email' else 'demo' end, (select auth.uid()))
  returning * into v_inv;
  perform private.log_admin_action('admins.invite', 'invitation', v_inv.id::text, null,
    jsonb_build_object('email', v_email, 'role', v_inv.role, 'delivery', v_inv.delivery), null);
  return private.invitation_reply(v_inv, v_code);
end;
$$;

-- Send again (super admin): a new code (the old one stops working) and 7 more days.
create or replace function public.admin_resend_invitation(p_invitation_id uuid, p_delivery text default 'demo')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv  public.admin_invitations;
  v_code text;
begin
  perform private.require_admin('admins.manage');
  select * into v_inv from public.admin_invitations where id = p_invitation_id for update;
  if not found then
    perform private.fail('NOT_FOUND', 'Invitation not found.');
  end if;
  if v_inv.status <> 'pending' then
    perform private.fail('INVALID_STATE', 'Only an open invitation can be sent again. Invite the email again instead.');
  end if;
  perform private.require_not_on_team(v_inv.email);
  v_code := private.invite_code();
  update public.admin_invitations
     set code_hash = private.invite_hash(v_code), delivery = case when p_delivery = 'email' then 'email' else 'demo' end,
         send_count = send_count + 1, sent_at = now(), expires_at = now() + interval '7 days', failed_attempts = 0
   where id = v_inv.id
  returning * into v_inv;
  perform private.log_admin_action('admins.invite_resend', 'invitation', v_inv.id::text, null,
    jsonb_build_object('email', v_inv.email, 'role', v_inv.role, 'send_count', v_inv.send_count), null);
  return private.invitation_reply(v_inv, v_code);
end;
$$;

-- Withdraw (super admin).
create or replace function public.admin_revoke_invitation(p_invitation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inv public.admin_invitations;
begin
  perform private.require_admin('admins.manage');
  update public.admin_invitations set status = 'revoked', revoked_at = now()
   where id = p_invitation_id and status = 'pending'
  returning * into v_inv;
  if not found then
    perform private.fail('NOT_FOUND', 'There is no open invitation to withdraw.');
  end if;
  perform private.log_admin_action('admins.invite_revoke', 'invitation', v_inv.id::text, null,
    jsonb_build_object('email', v_inv.email, 'role', v_inv.role), null);
  return jsonb_build_object('status', 'revoked', 'invitation_id', v_inv.id, 'email', v_inv.email);
end;
$$;

-- Join (the invited person, signed in with the invited email).
-- A wrong code is counted and answered with status 'wrong_code' (not raised:
-- a raised error would undo the count).
create or replace function public.accept_admin_invitation(p_code text, p_display_name text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_email text;
  v_inv   public.admin_invitations;
  v_left  integer;
  v_name  text := left(btrim(coalesce(p_display_name, '')), 80);
  v_label text;
begin
  if v_uid is null then
    perform private.fail('AUTH_REQUIRED', 'Sign in with the invited email first.');
  end if;
  select lower(u.email) into v_email from auth.users u where u.id = v_uid;
  select * into v_inv from public.admin_invitations
   where email = v_email and status = 'pending'
   order by created_at desc
   limit 1
   for update;
  if not found then
    perform private.fail('NO_INVITATION', format('There is no open invitation for %s. Sign in with the email the invitation was sent to.', v_email));
  end if;
  if v_inv.expires_at < now() then
    perform private.fail('INVITATION_EXPIRED', 'This invitation has expired. Ask your super admin to send it again.');
  end if;
  if v_inv.failed_attempts >= 5 then
    perform private.fail('INVITATION_LOCKED', 'Too many wrong codes. Ask your super admin to send the invitation again.');
  end if;
  if private.invite_hash(p_code) <> v_inv.code_hash then
    update public.admin_invitations set failed_attempts = failed_attempts + 1 where id = v_inv.id;
    v_left := 4 - v_inv.failed_attempts;
    return jsonb_build_object('status', 'wrong_code', 'message',
      case when v_left <= 0 then 'That code is not right, and the invitation is now locked. Ask your super admin to send it again.'
           else format('That code is not right. %s %s left.', v_left, case when v_left = 1 then 'try' else 'tries' end) end);
  end if;
  if exists (select 1 from public.platform_admins a
              where a.user_id = v_uid and a.role = 'super_admin' and a.is_active and a.revoked_at is null) then
    perform private.fail('ALREADY_ON_TEAM', 'This account is already a super admin.');
  end if;

  insert into public.platform_admins (user_id, role, is_active, require_mfa, granted_by, notes)
  values (v_uid, v_inv.role, true, false, v_inv.invited_by, 'Joined by invitation')
  on conflict (user_id) do update
    set role = excluded.role, is_active = true, revoked_at = null, require_mfa = false,
        granted_by = excluded.granted_by, granted_at = now(), notes = excluded.notes, updated_at = now();
  update public.admin_invitations set status = 'accepted', accepted_by = v_uid, accepted_at = now() where id = v_inv.id;
  if v_name <> '' then
    update public.profiles set display_name = v_name where id = v_uid;
  end if;

  v_label := private.admin_role_label(v_inv.role);
  perform private.log_admin_action('admins.join', 'invitation', v_inv.id::text, null,
    jsonb_build_object('email', v_email, 'role', v_inv.role), 'Joined with the invitation code');
  perform private.notify(v_inv.invited_by, 'team', 'Invitation accepted',
    format('%s joined the admin team as %s.', v_email, v_label), null, null);
  return jsonb_build_object('status', 'accepted', 'role', v_inv.role, 'role_label', v_label,
    'message', format('Welcome to the team! You are now %s.', v_label));
end;
$$;

grant execute on function public.admin_invite_member(text, text, text) to authenticated;
grant execute on function public.admin_resend_invitation(uuid, text) to authenticated;
grant execute on function public.admin_revoke_invitation(uuid) to authenticated;
grant execute on function public.accept_admin_invitation(text, text) to authenticated;
revoke execute on function public.admin_invite_member(text, text, text) from anon;
revoke execute on function public.admin_resend_invitation(uuid, text) from anon;
revoke execute on function public.admin_revoke_invitation(uuid) from anon;
revoke execute on function public.accept_admin_invitation(text, text) from anon;

-- 4. The console's list of invitations ------------------------------------------------------
create or replace view public.admin_invitation_cards with (security_invoker = true) as
select i.id,
       i.email,
       i.role::text as role,
       case i.role
         when 'operations_admin' then 'Operations'
         when 'finance_admin' then 'Finance'
         when 'support_agent' then 'Support agent'
         when 'content_moderator' then 'Content moderator'
         else 'Team member'
       end as role_label,
       case when i.status = 'pending' and i.expires_at < now() then 'expired' else i.status end as status,
       case when i.status = 'pending' and i.expires_at < now() then 'Expired'
            when i.status = 'pending' then 'Pending'
            when i.status = 'accepted' then 'Joined'
            else 'Withdrawn' end as status_label,
       case when i.status = 'pending' and i.expires_at < now() then 'danger'
            when i.status = 'pending' then 'warning'
            when i.status = 'accepted' then 'success'
            else 'neutral' end as status_tone,
       i.delivery,
       coalesce(nullif(btrim(p.display_name), ''), 'A super admin') as invited_by_name,
       i.send_count,
       i.sent_at,
       i.expires_at,
       i.accepted_at,
       i.created_at
  from public.admin_invitations i
  left join public.profiles p on p.id = i.invited_by;
comment on view public.admin_invitation_cards is 'Admin team invitations for the console (admins.manage), newest first by created_at.';
grant select on public.admin_invitation_cards to authenticated;

-- #############################################################################
-- 34_full_app_v2_overview_periods.sql
-- #############################################################################

-- 34: The Master Admin Overview by period.
--
-- The console picks a period (week, month, quarter or year) and shows:
--   * admin_period_kpis        this period so far against the SAME DAYS of the
--                              previous period (fair comparisons mid-period)
--   * admin_period_series      the trend: 12 weeks, 12 months, 8 quarters or 3 years
--   * admin_period_mix         bookings this period by kind (items, places, services)
--   * admin_period_categories  top 6 categories by host sales this period
--   * admin_period_hosts       top 5 hosts by Ovrino commission this period
-- Money counts when a booking is completed (private.completed_at), as in the
-- rest of the console. Times are Manila time.
--
-- Aggregates only, read with the view owner's rights so every role that may
-- open the Overview (analytics.read) sees complete totals; each view returns
-- nothing to anyone else. Re-runnable.

-- 1. This period so far, and the same days of the previous period ----------------------------
create or replace view public.admin_period_kpis as
with g(grain, sort, label, compare_label, step) as (
  values ('week', 1, 'This week', 'vs the same days last week', interval '7 days'),
         ('month', 2, 'This month', 'vs the same days last month', interval '1 month'),
         ('quarter', 3, 'This quarter', 'vs the same days last quarter', interval '3 months'),
         ('year', 4, 'This year', 'vs the same days last year', interval '1 year')
), w as (
  select g.grain, g.sort, g.label, g.compare_label,
         date_trunc(g.grain, now() at time zone 'Asia/Manila') as cur_start,
         now() at time zone 'Asia/Manila' as cur_end,
         date_trunc(g.grain, now() at time zone 'Asia/Manila') - g.step as prev_start,
         (now() at time zone 'Asia/Manila') - g.step as prev_end
  from g
), done as (
  select private.completed_at(b.id, b.updated_at) at time zone 'Asia/Manila' as at, b.subtotal, b.owner_commission
  from public.bookings b
  where b.status = 'completed'
), made as (
  select b.created_at at time zone 'Asia/Manila' as at, b.status::text as status
  from public.bookings b
), joined as (
  select p.created_at at time zone 'Asia/Manila' as at, p.account_type::text as type
  from public.profiles p
  where p.account_type is not null
)
select w.grain as id, w.grain, w.sort, w.label, w.compare_label,
       coalesce((select sum(d.owner_commission) from done d where d.at >= w.cur_start and d.at < w.cur_end), 0)::float8 as commission,
       coalesce((select sum(d.owner_commission) from done d where d.at >= w.prev_start and d.at < w.prev_end), 0)::float8 as commission_prev,
       coalesce((select sum(d.subtotal) from done d where d.at >= w.cur_start and d.at < w.cur_end), 0)::float8 as sales,
       coalesce((select sum(d.subtotal) from done d where d.at >= w.prev_start and d.at < w.prev_end), 0)::float8 as sales_prev,
       (select count(*) from done d where d.at >= w.cur_start and d.at < w.cur_end)::int as completed,
       (select count(*) from done d where d.at >= w.prev_start and d.at < w.prev_end)::int as completed_prev,
       (select count(*) from made m where m.at >= w.cur_start and m.at < w.cur_end)::int as bookings,
       (select count(*) from made m where m.at >= w.prev_start and m.at < w.prev_end)::int as bookings_prev,
       (select count(*) from made m where m.at >= w.cur_start and m.at < w.cur_end
          and m.status in ('canceled', 'declined', 'expired'))::int as canceled,
       (select count(*) from made m where m.at >= w.prev_start and m.at < w.prev_end
          and m.status in ('canceled', 'declined', 'expired'))::int as canceled_prev,
       (select count(*) from joined j where j.at >= w.cur_start and j.at < w.cur_end and j.type = 'renter')::int as new_customers,
       (select count(*) from joined j where j.at >= w.prev_start and j.at < w.prev_end and j.type = 'renter')::int as new_customers_prev,
       (select count(*) from joined j where j.at >= w.cur_start and j.at < w.cur_end and j.type = 'owner')::int as new_hosts,
       (select count(*) from joined j where j.at >= w.prev_start and j.at < w.prev_end and j.type = 'owner')::int as new_hosts_prev
from w
where (select private.has_admin_permission('analytics.read'));

-- 2. The trend: one row per bucket --------------------------------------------------------------
create or replace view public.admin_period_series as
with g(grain, buckets, step) as (
  values ('week', 12, interval '7 days'), ('month', 12, interval '1 month'),
         ('quarter', 8, interval '3 months'), ('year', 3, interval '1 year')
), b as (
  select g.grain, g.step, i.i as sort,
         date_trunc(g.grain, now() at time zone 'Asia/Manila') - g.step * (g.buckets - 1 - i.i) as bucket_start
  from g
  cross join lateral generate_series(0, g.buckets - 1) as i(i)
), done as (
  select private.completed_at(bk.id, bk.updated_at) at time zone 'Asia/Manila' as at, bk.subtotal, bk.owner_commission
  from public.bookings bk
  where bk.status = 'completed'
), made as (
  select bk.created_at at time zone 'Asia/Manila' as at
  from public.bookings bk
), joined as (
  select p.created_at at time zone 'Asia/Manila' as at, p.account_type::text as type
  from public.profiles p
  where p.account_type is not null
)
select b.grain || ':' || to_char(b.bucket_start, 'YYYY-MM-DD') as id,
       b.grain,
       b.sort,
       b.bucket_start::date as bucket_start,
       case b.grain
         when 'week' then to_char(b.bucket_start, 'Mon FMDD')
         when 'month' then to_char(b.bucket_start, 'Mon')
         when 'quarter' then 'Q' || to_char(b.bucket_start, 'Q') || ' ' || to_char(b.bucket_start, 'YY')
         else to_char(b.bucket_start, 'YYYY')
       end as label,
       coalesce((select sum(d.owner_commission) from done d
                  where d.at >= b.bucket_start and d.at < b.bucket_start + b.step), 0)::float8 as commission,
       coalesce((select sum(d.subtotal) from done d
                  where d.at >= b.bucket_start and d.at < b.bucket_start + b.step), 0)::float8 as sales,
       (select count(*) from done d where d.at >= b.bucket_start and d.at < b.bucket_start + b.step)::int as completed,
       (select count(*) from made m where m.at >= b.bucket_start and m.at < b.bucket_start + b.step)::int as bookings,
       (select count(*) from joined j
         where j.at >= b.bucket_start and j.at < b.bucket_start + b.step and j.type = 'renter')::int as new_customers,
       (select count(*) from joined j
         where j.at >= b.bucket_start and j.at < b.bucket_start + b.step and j.type = 'owner')::int as new_hosts
from b
where (select private.has_admin_permission('analytics.read'));

-- 3. Bookings this period by kind ---------------------------------------------------------------
create or replace view public.admin_period_mix as
with g(grain) as (values ('week'), ('month'), ('quarter'), ('year')),
k(kind, label, sort) as (values ('item', 'Items', 1), ('place', 'Places', 2), ('service', 'Services', 3)),
made as (
  select bk.created_at at time zone 'Asia/Manila' as at,
         case when l.type = 'service' then 'service' when c.is_place then 'place' else 'item' end as kind,
         bk.subtotal
  from public.bookings bk
  join public.listings l on l.id = bk.listing_id
  join public.categories c on c.id = l.category_id
)
select g.grain || ':' || k.kind as id, g.grain, k.kind, k.label, k.sort,
       (select count(*) from made m
         where m.kind = k.kind and m.at >= date_trunc(g.grain, now() at time zone 'Asia/Manila'))::int as bookings,
       coalesce((select sum(m.subtotal) from made m
         where m.kind = k.kind and m.at >= date_trunc(g.grain, now() at time zone 'Asia/Manila')), 0)::float8 as value
from g
cross join k
where (select private.has_admin_permission('analytics.read'));

-- 4. Top categories this period (host sales of completed bookings) ------------------------------
create or replace view public.admin_period_categories as
with g(grain) as (values ('week'), ('month'), ('quarter'), ('year')),
done as (
  select private.completed_at(bk.id, bk.updated_at) at time zone 'Asia/Manila' as at, c.name as category, bk.subtotal
  from public.bookings bk
  join public.listings l on l.id = bk.listing_id
  join public.categories c on c.id = l.category_id
  where bk.status = 'completed'
), agg as (
  select g.grain, d.category, count(*)::int as bookings, sum(d.subtotal)::float8 as sales
  from g
  join done d on d.at >= date_trunc(g.grain, now() at time zone 'Asia/Manila')
  group by g.grain, d.category
), ranked as (
  select a.*, row_number() over (partition by a.grain order by a.sales desc, a.category) as rank
  from agg a
)
select r.grain || ':' || r.rank as id, r.grain, r.rank::int as rank, r.category, r.bookings, r.sales
from ranked r
where r.rank <= 6 and (select private.has_admin_permission('analytics.read'));

-- 5. Top hosts this period (Ovrino commission) --------------------------------------------------
create or replace view public.admin_period_hosts as
with g(grain) as (values ('week'), ('month'), ('quarter'), ('year')),
done as (
  select private.completed_at(bk.id, bk.updated_at) at time zone 'Asia/Manila' as at, bk.owner_id, bk.subtotal, bk.owner_commission
  from public.bookings bk
  where bk.status = 'completed'
), agg as (
  select g.grain, d.owner_id, count(*)::int as completed, sum(d.subtotal)::float8 as sales, sum(d.owner_commission)::float8 as commission
  from g
  join done d on d.at >= date_trunc(g.grain, now() at time zone 'Asia/Manila')
  group by g.grain, d.owner_id
), ranked as (
  select a.*, row_number() over (partition by a.grain order by a.commission desc, a.owner_id) as rank
  from agg a
)
select r.grain || ':' || r.owner_id as id, r.grain, r.rank::int as rank, r.owner_id,
       coalesce(nullif(s.store_name, ''), p.display_name, '') as store_name,
       coalesce(p.display_name, '') as display_name,
       coalesce(p.avatar_url, '') as avatar_url,
       r.completed, r.sales, r.commission
from ranked r
join public.profiles p on p.id = r.owner_id
left join public.owner_storefronts s on s.owner_id = r.owner_id
where r.rank <= 5 and (select private.has_admin_permission('analytics.read'));

revoke all on public.admin_period_kpis, public.admin_period_series, public.admin_period_mix,
  public.admin_period_categories, public.admin_period_hosts from anon;
grant select on public.admin_period_kpis, public.admin_period_series, public.admin_period_mix,
  public.admin_period_categories, public.admin_period_hosts to authenticated;

-- #############################################################################
-- Done
-- #############################################################################
do $done$
begin
  raise notice 'Ovrino database installed. Next: 2_seed_settings.sql';
end
$done$;

commit;
