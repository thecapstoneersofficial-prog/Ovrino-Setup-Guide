-- =============================================================================
-- Ovrino Full App | 2_seed_settings.sql | Your marketplace settings
-- =============================================================================
-- What it does : Saves your commission, delivery fee, payout timing and
--                verification rules.
-- Where to run : Supabase Dashboard > SQL Editor > New query, after
--                1_schema.sql has finished.
-- How to use   : 1. Change the values in the EDIT HERE block below (or keep
--                   the defaults; they work well to start).
--                2. Paste the whole file into the SQL Editor and click Run.
-- Safe to run  : Every value is checked before anything is saved. You can run
--                it again at any time to change the settings. The commission
--                rate can also be changed later in the app: Master Admin >
--                Platform settings.
-- Good to know : Ovrino shows prices in Philippine pesos (PHP, ₱) and counts
--                calendar days in Manila time. Payments start in demo mode
--                (simulated); the setup guide explains how to go live.
-- Next step    : 3_bootstrap_admin.sql
-- =============================================================================

begin;

do $settings$
declare
  -- ===== EDIT HERE ==========================================================
  commission_percent numeric := 10;            -- your share of each completed booking, taken from the host's payout: 0 to 30
  delivery_fee       numeric := 150;           -- pesos a customer pays when they choose Delivery: 0 to 10000
  delivery_fee_to    text    := 'owner';       -- who keeps the delivery fee: 'owner' (the host) or 'platform' (you)
  payout_hold_days   integer := 3;             -- days a host's money waits after a booking is completed (time to report a problem): 0 to 30
  checkout_hold_min  integer := 15;            -- minutes a checkout keeps the dates while the customer pays: 5 to 120
  max_booking_days   integer := 90;            -- longest rental one booking may cover: 1 to 365
  verify_customers   boolean := true;          -- customers need an approved ID before they can book
  verify_hosts       boolean := true;          -- hosts need an approved ID and business document before they can publish
  support_email      text    := '';            -- optional: your support address, kept with your settings, for example 'support@yourbusiness.com'
  environment        text    := 'production';  -- 'production' for your real app ('staging' only for a separate test copy)
  -- ==========================================================================
begin
  if to_regclass('public.platform_settings') is null then
    raise exception 'Run 1_schema.sql first: the settings table does not exist yet.';
  end if;

  delivery_fee_to := lower(trim(delivery_fee_to));
  support_email   := lower(trim(support_email));
  environment     := lower(trim(environment));

  if commission_percent is null or commission_percent < 0 or commission_percent > 30 then
    raise exception 'commission_percent must be between 0 and 30 (got %).', commission_percent;
  end if;
  if delivery_fee is null or delivery_fee < 0 or delivery_fee > 10000 then
    raise exception 'delivery_fee must be between 0 and 10000 pesos (got %).', delivery_fee;
  end if;
  if delivery_fee_to not in ('owner', 'platform') then
    raise exception 'delivery_fee_to must be ''owner'' or ''platform'' (got "%").', delivery_fee_to;
  end if;
  if payout_hold_days is null or payout_hold_days < 0 or payout_hold_days > 30 then
    raise exception 'payout_hold_days must be between 0 and 30 (got %).', payout_hold_days;
  end if;
  if checkout_hold_min is null or checkout_hold_min < 5 or checkout_hold_min > 120 then
    raise exception 'checkout_hold_min must be between 5 and 120 (got %).', checkout_hold_min;
  end if;
  if max_booking_days is null or max_booking_days < 1 or max_booking_days > 365 then
    raise exception 'max_booking_days must be between 1 and 365 (got %).', max_booking_days;
  end if;
  if verify_customers is null or verify_hosts is null then
    raise exception 'verify_customers and verify_hosts must be true or false.';
  end if;
  if support_email <> '' and support_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'support_email must be an email address, or '''' to leave it empty (got "%").', support_email;
  end if;
  if environment not in ('production', 'staging', 'development') then
    raise exception 'environment must be ''production'' or ''staging'' (got "%").', environment;
  end if;

  update public.platform_settings set value = to_jsonb(round(commission_percent / 100, 4)), updated_at = now() where key = 'owner_commission_rate';
  update public.platform_settings set value = to_jsonb(0), updated_at = now() where key = 'renter_fee_rate';
  update public.platform_settings set value = to_jsonb(delivery_fee), updated_at = now() where key = 'delivery_fee';
  update public.platform_settings set value = to_jsonb(delivery_fee_to), updated_at = now() where key = 'delivery_fee_recipient';
  update public.platform_settings set value = to_jsonb(payout_hold_days), updated_at = now() where key = 'payout_hold_days';
  update public.platform_settings set value = to_jsonb(checkout_hold_min), updated_at = now() where key = 'hold_minutes';
  update public.platform_settings set value = to_jsonb(max_booking_days), updated_at = now() where key = 'max_booking_days';
  update public.platform_settings set value = to_jsonb(verify_customers), updated_at = now() where key = 'require_verified_renter';
  update public.platform_settings set value = to_jsonb(verify_hosts), updated_at = now() where key = 'require_verified_owner';
  update public.platform_settings set value = to_jsonb(support_email), updated_at = now() where key = 'support_email';
  update public.platform_settings set value = to_jsonb(environment), updated_at = now() where key = 'environment';

  raise notice 'Settings saved: % percent commission, % peso delivery fee (to %), payouts after % days, environment %.',
    commission_percent, delivery_fee, delivery_fee_to, payout_hold_days, environment;
end
$settings$;

commit;
