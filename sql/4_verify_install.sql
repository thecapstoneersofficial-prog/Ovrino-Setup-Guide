-- =============================================================================
-- Ovrino Full App | 4_verify_install.sql | Installation check (read-only)
-- =============================================================================
-- What it does : Checks that the installation is complete. It only reads; it
--                never changes anything, so you can run it at any time.
-- Where to run : Supabase Dashboard > SQL Editor > New query > Run.
-- Result       : One row per check. Every row should say PASS. A row that says
--                TODO names the setup step that is still open. A row that says
--                FAIL means 1_schema.sql did not finish: create a new Supabase
--                project and start again from step 2 of the setup guide.
-- =============================================================================

with app_tables as (
  select c.relname, c.relrowsecurity as rls
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'r'
    and c.relname in ('profiles', 'renter_profiles', 'owner_profiles', 'owner_storefronts', 'categories', 'listings',
                      'listing_images', 'bookings', 'listing_reviews', 'platform_settings', 'platform_admins', 'admin_audit_logs',
                      'notifications', 'support_tickets', 'admin_invitations')
),
counts as (
  select
    (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind = 'r') as tables,
    (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind = 'r' and c.relrowsecurity) as protected,
    (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relkind = 'v') as views,
    (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where n.nspname in ('public', 'private') and p.prokind = 'f'
        and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')) as functions
),
setting(key, value) as (
  select key, value #>> '{}' from public.platform_settings
),
checks(sort, check_name, status, detail) as (
  select 1, 'Tables installed (1_schema.sql)',
         case when (select count(*) from app_tables) = 15 and (select tables from counts) >= 38 then 'PASS' else 'FAIL' end,
         (select tables from counts) || ' tables and ' || (select views from counts) || ' views found (38 and 38 expected)'
  union all
  select 2, 'Row-level security on every table',
         case when (select protected from counts) = (select tables from counts) then 'PASS' else 'FAIL' end,
         (select protected from counts) || ' of ' || (select tables from counts) || ' tables protected'
  union all
  select 3, 'Server functions installed',
         case when (select functions from counts) >= 186 then 'PASS' else 'FAIL' end,
         (select functions from counts) || ' functions found (186 expected)'
  union all
  select 4, 'New sign-ins get a profile',
         case when exists (select 1 from pg_trigger where tgname = 'on_auth_user_created' and tgrelid = 'auth.users'::regclass)
              then 'PASS' else 'FAIL' end,
         'trigger on_auth_user_created on auth.users'
  union all
  select 5, 'Storage buckets for photos and documents',
         case when (select count(*) from storage.buckets
                     where id in ('avatars', 'listing-images', 'storefront-media', 'identity-documents', 'booking-evidence')) = 5
              then 'PASS' else 'FAIL' end,
         (select coalesce(string_agg(id, ', ' order by id), 'none') from storage.buckets
           where id in ('avatars', 'listing-images', 'storefront-media', 'identity-documents', 'booking-evidence'))
  union all
  select 6, 'Daily payout job (pg_cron)',
         case when exists (select 1 from cron.job where jobname = 'ovrino-payouts-daily' and active) then 'PASS' else 'FAIL' end,
         'ovrino-payouts-daily runs every day at 00:15 Manila time'
  union all
  select 7, 'Categories',
         case when (select count(*) from public.categories where is_active) >= 19 then 'PASS' else 'FAIL' end,
         (select count(*) from public.categories where is_active) || ' active categories (19 to start)'
  union all
  select 8, 'Your settings (2_seed_settings.sql)',
         case when (select value from setting where key = 'environment') = 'production' then 'PASS' else 'TODO' end,
         'environment ' || coalesce((select value from setting where key = 'environment'), '?')
           || ' | commission ' || coalesce(round((select value from setting where key = 'owner_commission_rate')::numeric * 100, 1)::text, '?') || '%'
           || ' | payments ' || coalesce((select value from setting where key = 'payment_mode'), '?')
           || case when (select value from setting where key = 'environment') = 'production' then '' else ' | run 2_seed_settings.sql' end
  union all
  select 9, 'First super admin (3_bootstrap_admin.sql)',
         case when exists (select 1 from public.platform_admins where role = 'super_admin' and is_active and revoked_at is null)
              then 'PASS' else 'TODO' end,
         coalesce((select string_agg(u.email, ', ') from public.platform_admins a join auth.users u on u.id = a.user_id
                    where a.role = 'super_admin' and a.is_active and a.revoked_at is null), 'run 3_bootstrap_admin.sql')
)
select check_name, status, detail from checks order by sort;
