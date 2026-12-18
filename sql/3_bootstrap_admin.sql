-- =============================================================================
-- Ovrino Full App | 3_bootstrap_admin.sql | Your first super admin
-- =============================================================================
-- What it does : Makes one existing sign-in account the first super admin of
--                the Master Admin console (the company owner: every section,
--                the team, the settings and your earnings). Everyone else
--                joins later by email invitation from the console (Master
--                Admin > Admin team).
-- Before you run it:
--   1. Create the account: Supabase Dashboard > Authentication > Users >
--      Add user > Create new user. Enter your email and a password and tick
--      "Auto Confirm User". Click Create user.
--   2. Below, replace you@yourcompany.com with that email. Keep the single
--      quotes:   admin_email text := 'maria@mybusiness.com';
-- Where to run : Supabase Dashboard > SQL Editor > New query > Run.
-- Safe to run  : It stops with a clear message if the email is still the
--                example, has no account, has not confirmed its email, or if a
--                super admin already exists. Never put a password here.
-- Later        : Super admins can only be added or removed here, in the SQL
--                Editor, never from the app:
--                  select public.add_super_admin('their@email.com');
--                  select public.remove_super_admin('their@email.com', 'Left the company');
-- Check        : Run 4_verify_install.sql afterwards; every row should say PASS.
-- =============================================================================

begin;

do $bootstrap$
declare
  admin_email text := 'you@yourcompany.com';   -- <== your email here
  v_user uuid;
begin
  if to_regclass('public.platform_admins') is null then
    raise exception 'Run 1_schema.sql first: the Master Admin tables do not exist yet.';
  end if;
  admin_email := lower(trim(admin_email));
  if admin_email = 'you@yourcompany.com' or admin_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'Replace you@yourcompany.com with the email of your account (the one you created in Authentication > Users).';
  end if;
  if exists (select 1 from public.platform_admins where role = 'super_admin' and is_active and revoked_at is null) then
    raise exception 'A super admin already exists. To add another one, run: select public.add_super_admin(''their@email.com'');';
  end if;
  select u.id into v_user from auth.users u where lower(u.email) = admin_email and u.deleted_at is null;
  if v_user is null then
    raise exception 'No account uses %. Create it in Authentication > Users > Add user > Create new user (tick Auto Confirm User), then run this again.', admin_email;
  end if;
  if not exists (select 1 from auth.users u where u.id = v_user and u.email_confirmed_at is not null) then
    raise exception 'The account % has not confirmed its email. Recreate it in Authentication > Users with "Auto Confirm User" ticked.', admin_email;
  end if;

  perform public.add_super_admin(admin_email);
  raise notice 'Super admin ready: %. Open the app, tap Master Admin on the sign-in screen, and sign in with this account.', admin_email;
end
$bootstrap$;

commit;
