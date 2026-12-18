// Adapter registry. Booking code calls getAdapter(); it never imports a provider.
import { HttpError } from '../http.ts';
import { paymongoAdapter } from './paymongo.ts';
import { stripeAdapter } from './stripe.ts';
import { xenditAdapter } from './xendit.ts';
import type { PaymentAdapter } from './types.ts';

export const env = (name: string): string | undefined => Deno.env.get(name);

// Fail closed: an unknown or missing provider never falls back to simulation.
export function getAdapter(provider: string | null | undefined): PaymentAdapter {
  switch (provider) {
    case 'paymongo': return paymongoAdapter(env);
    case 'xendit': return xenditAdapter(env);
    case 'stripe': return stripeAdapter(env);
    default:
      throw new HttpError(503, 'PAYMENTS_NOT_CONFIGURED',
        'Live payments need the PAYMENT_PROVIDER secret (stripe, paymongo or xendit) and that provider\'s keys.');
  }
}

export function liveProvider(): string {
  return (Deno.env.get('PAYMENT_PROVIDER') ?? '').trim().toLowerCase();
}

// Same mapping as private.normalize_method() in the database.
export function normalizeMethod(method: string): string {
  const m = method.trim().toLowerCase();
  if (m === 'gcash') return 'gcash';
  if (m === 'maya' || m === 'paymaya') return 'maya';
  if (['card', 'credit or debit card', 'credit card', 'debit card'].includes(m)) return 'card';
  if (m === 'online banking' || m === 'online_banking') return 'online_banking';
  if (m === 'qrph' || m === 'qr ph') return 'qrph';
  if (m === 'grab_pay' || m === 'grabpay') return 'grab_pay';
  return 'other';
}
