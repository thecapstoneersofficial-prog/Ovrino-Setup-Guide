// GET|POST /functions/v1/payments-config-check   (any signed-in user)
// Reports whether live payments are configured. Returns yes/no flags only,
// never a secret value.
import { json, serve } from '../_shared/http.ts';
import { getSetting, requireUser, serviceKeySource } from '../_shared/supabase.ts';
import { liveProvider } from '../_shared/payments/index.ts';

const has = (name: string): boolean => Boolean(Deno.env.get(name));

serve(async (req) => {
  await requireUser(req);
  const mode = await getSetting<string>('payment_mode', 'demo');
  const provider = liveProvider() || null;
  const providerKeys = provider === 'stripe' ? has('STRIPE_SECRET_KEY')
    : provider === 'paymongo' ? has('PAYMONGO_SECRET_KEY')
    : provider === 'xendit' ? has('XENDIT_SECRET_KEY') : false;
  const webhookSecret = provider === 'stripe' ? has('STRIPE_WEBHOOK_SECRET')
    : provider === 'paymongo' ? has('PAYMONGO_WEBHOOK_SECRET')
    : provider === 'xendit' ? has('XENDIT_CALLBACK_TOKEN') : false;
  return json({
    payment_mode: mode,
    provider,
    provider_keys_present: providerKeys,
    webhook_secret_present: webhookSecret,
    payout_encryption_key_present: has('PAYOUT_ENCRYPTION_KEY'),
    app_deep_link_present: has('APP_DEEP_LINK'),
    service_key_source: serviceKeySource(),
    ready_for_live_payments: mode === 'live' && Boolean(provider) && providerKeys && webhookSecret,
  });
});
