// Stripe adapter. Uses Stripe Checkout (Stripe's hosted payment page), so the
// app needs no Stripe package: it opens the checkout link and the webhook
// confirms the payment. Requires the BUYER'S own Stripe account:
//   PAYMENT_PROVIDER       stripe
//   STRIPE_SECRET_KEY      sk_test_… (testing) or sk_live_… (after activation);
//                          a restricted key (rk_…) with Checkout Sessions, Refunds
//                          and Payouts write access also works
//   STRIPE_WEBHOOK_SECRET  whsec_… from the webhook endpoint you add for
//                          <SUPABASE_URL>/functions/v1/payments-webhook?provider=stripe
//                          with the events checkout.session.completed,
//                          checkout.session.async_payment_succeeded,
//                          checkout.session.async_payment_failed,
//                          checkout.session.expired, refund.created,
//                          refund.updated, refund.failed, payout.paid,
//                          payout.failed and payout.canceled
// Payment methods are the ones enabled in the Stripe Dashboard (dynamic
// payment methods); amounts are in centavos (PHP is a two-decimal currency).
import { hmacSha256Hex, timingSafeEqual } from '../crypto.ts';
import {
  ProviderError,
  type CheckoutInput, type CheckoutResult, type EnvReader, type PaymentAdapter,
  type RefundInput, type RefundResult, type StatusResult, type WebhookEvent,
} from './types.ts';

const API = 'https://api.stripe.com/v1';
const TOLERANCE_SECONDS = 300;          // Stripe's recommended signature window
const MIN_SESSION_SECONDS = 1800;       // Checkout Sessions live 30 minutes to 24 hours
const MAX_SESSION_SECONDS = 86400;

const toCentavos = (php: number): number => Math.round(php * 100);

// deno-lint-ignore no-explicit-any
type Json = any;

/// Stripe's form encoding: nested objects as a[b][c]=v, arrays as a[0]=v.
export function formEncode(value: Record<string, unknown>): string {
  const pairs: string[] = [];
  const walk = (prefix: string, v: unknown) => {
    if (v === undefined || v === null) return;
    if (Array.isArray(v)) {
      v.forEach((item, i) => walk(`${prefix}[${i}]`, item));
    } else if (typeof v === 'object') {
      for (const [k, inner] of Object.entries(v as Record<string, unknown>)) walk(prefix ? `${prefix}[${k}]` : k, inner);
    } else {
      pairs.push(`${encodeURIComponent(prefix)}=${encodeURIComponent(String(v))}`);
    }
  };
  walk('', value);
  return pairs.join('&');
}

function stripeApi(env: EnvReader, fetchImpl: typeof fetch) {
  const secretKey = (): string => {
    const key = env('STRIPE_SECRET_KEY');
    if (!key) throw new ProviderError('STRIPE_SECRET_KEY is not set.', 503);
    return key;
  };
  return async function api(path: string, method: 'GET' | 'POST', body?: Record<string, unknown>, idempotencyKey?: string): Promise<Json> {
    const headers: Record<string, string> = {
      Authorization: `Bearer ${secretKey()}`,
      'Content-Type': 'application/x-www-form-urlencoded',
    };
    if (idempotencyKey) headers['Idempotency-Key'] = idempotencyKey;
    const response = await fetchImpl(API + path, { method, headers, body: body ? formEncode(body) : undefined });
    const payload = await response.json().catch(() => ({}));
    if (!response.ok) {
      const detail = payload?.error?.message ?? `Stripe request failed (${response.status}).`;
      throw new ProviderError(detail, response.status >= 500 ? 502 : 400);
    }
    return payload;
  };
}

const refundStatus = (s: string | undefined): 'processing' | 'succeeded' | 'failed' =>
  s === 'succeeded' ? 'succeeded' : s === 'failed' || s === 'canceled' ? 'failed' : 'processing';

export function stripeAdapter(env: EnvReader, fetchImpl: typeof fetch = fetch): PaymentAdapter {
  const api = stripeApi(env, fetchImpl);

  return {
    id: 'stripe',

    async createCheckout(input: CheckoutInput): Promise<CheckoutResult> {
      const lifetime = Math.min(MAX_SESSION_SECONDS, Math.max(MIN_SESSION_SECONDS, input.expiresInSeconds));
      const session = await api('/checkout/sessions', 'POST', {
        mode: 'payment',
        line_items: [{
          quantity: 1,
          price_data: {
            currency: input.currency.toLowerCase(),
            unit_amount: toCentavos(input.amount),
            product_data: { name: `Ovrino booking ${input.bookingRef}`, description: input.description.slice(0, 255) },
          },
        }],
        success_url: input.successUrl,
        cancel_url: input.cancelUrl,
        client_reference_id: input.transactionId,
        customer_email: input.customerEmail ?? undefined,
        expires_at: Math.floor(Date.now() / 1000) + lifetime,
        metadata: { transaction_id: input.transactionId, booking_ref: input.bookingRef },
        payment_intent_data: {
          description: input.description.slice(0, 255),
          metadata: { transaction_id: input.transactionId, booking_ref: input.bookingRef },
        },
      }, `ovrino-checkout-${input.transactionId}`);
      return { providerRef: session.id, checkoutUrl: session.url ?? null, status: 'pending' };
    },

    async getStatus(providerRef: string): Promise<StatusResult> {
      const session = await api(`/checkout/sessions/${encodeURIComponent(providerRef)}?expand[]=payment_intent`, 'GET');
      const intent = session.payment_intent;
      const paymentRef = typeof intent === 'string' ? intent : intent?.id ?? null;
      if (session.payment_status === 'paid' || session.payment_status === 'no_payment_required') {
        return { status: 'succeeded', paymentRef, amount: session.amount_total != null ? session.amount_total / 100 : null };
      }
      if (session.status === 'expired') return { status: 'expired' };
      if (intent?.status === 'processing') return { status: 'processing' };
      return { status: 'pending' };
    },

    async cancel(providerRef: string): Promise<void> {
      try {
        await api(`/checkout/sessions/${encodeURIComponent(providerRef)}/expire`, 'POST', {});
      } catch (e) {
        // A session that is already complete or expired has nothing to cancel.
        if (!(e instanceof ProviderError) || e.status !== 400) throw e;
      }
    },

    async refund(input: RefundInput): Promise<RefundResult> {
      const refund = await api('/refunds', 'POST', {
        payment_intent: input.paymentRef,
        amount: toCentavos(input.amount),
        reason: input.reason === 'dispute' ? undefined : 'requested_by_customer',
        metadata: { ovrino_reason: input.reason, ovrino_key: input.idempotencyKey },
      }, `ovrino-refund-${input.idempotencyKey}`);
      return { refundRef: refund.id, status: refundStatus(refund.status) };
    },

    // Stripe-Signature: t=<unix>,v1=<hmac>[,v1=<hmac>…]
    // HMAC-SHA256(webhook secret, `${t}.${raw body}`), compared in constant time.
    async verifyWebhook(headers: Headers, rawBody: string): Promise<boolean> {
      const secret = env('STRIPE_WEBHOOK_SECRET');
      const header = headers.get('stripe-signature');
      if (!secret || !header) return false;
      let t = '';
      const signatures: string[] = [];
      for (const pair of header.split(',')) {
        const i = pair.indexOf('=');
        if (i <= 0) continue;
        const k = pair.slice(0, i).trim();
        const v = pair.slice(i + 1).trim();
        if (k === 't') t = v;
        else if (k === 'v1') signatures.push(v.toLowerCase());
      }
      const ts = Number(t);
      if (!t || !Number.isFinite(ts) || Math.abs(Date.now() / 1000 - ts) > TOLERANCE_SECONDS || signatures.length === 0) return false;
      let livemode = false;
      try {
        livemode = Boolean(JSON.parse(rawBody)?.livemode);
      } catch {
        return false;
      }
      // A live key never accepts test-mode events, and vice versa.
      const key = env('STRIPE_SECRET_KEY') ?? '';
      const liveKey = key.startsWith('sk_live_') || key.startsWith('rk_live_');
      const testKey = key.startsWith('sk_test_') || key.startsWith('rk_test_');
      if ((liveKey && !livemode) || (testKey && livemode)) return false;
      const expected = await hmacSha256Hex(secret, `${t}.${rawBody}`);
      return signatures.some((s) => timingSafeEqual(expected, s));
    },

    parseWebhook(rawBody: string): WebhookEvent {
      const event = JSON.parse(rawBody) ?? {};
      const type: string = event.type ?? 'unknown';
      const o = event.data?.object ?? {};
      const base = { eventId: String(event.id ?? ''), type, livemode: Boolean(event.livemode) };
      const intentId = (v: unknown): string | null => (typeof v === 'string' ? v : (v as Json)?.id ?? null);

      if ((type === 'checkout.session.completed' && o.payment_status === 'paid') || type === 'checkout.session.async_payment_succeeded') {
        return {
          ...base,
          kind: 'payment_succeeded',
          providerRef: o.id ?? null,
          paymentRef: intentId(o.payment_intent),
          amount: o.amount_total != null ? o.amount_total / 100 : null,
          transactionId: o.metadata?.transaction_id ?? o.client_reference_id ?? null,
        };
      }
      if (type === 'checkout.session.async_payment_failed') {
        return { ...base, kind: 'payment_failed', providerRef: o.id ?? null, transactionId: o.metadata?.transaction_id ?? o.client_reference_id ?? null };
      }
      if (type === 'checkout.session.expired') {
        return { ...base, kind: 'checkout_expired', providerRef: o.id ?? null, transactionId: o.metadata?.transaction_id ?? o.client_reference_id ?? null };
      }
      if (type === 'refund.created' || type === 'refund.updated' || type === 'refund.failed') {
        return { ...base, kind: 'refund_update', refunds: o.id ? [{ refundRef: String(o.id), status: refundStatus(o.status) }] : [] };
      }
      if (type === 'payout.paid' || type === 'payout.failed' || type === 'payout.canceled') {
        return {
          ...base,
          kind: 'payout_update',
          payout: {
            payoutRef: String(o.id ?? ''),
            status: type === 'payout.paid' ? 'paid' : 'failed',
            failureMessage: type === 'payout.paid' ? null : (o.failure_message ?? (type === 'payout.canceled' ? 'Canceled in Stripe.' : 'Stripe could not send the payout.')),
          },
        };
      }
      return { ...base, kind: 'ignored' };
    },

    sanitize(rawBody: string): Record<string, unknown> {
      try {
        const event = JSON.parse(rawBody) ?? {};
        const o = event.data?.object ?? {};
        return {
          id: event.id, type: event.type, livemode: event.livemode,
          object: {
            id: o.id, object: o.object, status: o.status, payment_status: o.payment_status,
            amount: o.amount ?? o.amount_total, currency: o.currency, metadata: o.metadata ?? null,
            client_reference_id: o.client_reference_id ?? null,
            payment_intent: typeof o.payment_intent === 'string' ? o.payment_intent : o.payment_intent?.id ?? null,
          },
        };
      } catch {
        return { unparsable: true };
      }
    },
  };
}

export interface PayoutInput {
  withdrawalId: string;   // our platform_withdrawals.id (metadata and idempotency key)
  amount: number;         // PHP
  currency: string;
  description: string;
}

/// A payout from the platform's Stripe balance to the bank account on the
/// buyer's Stripe account (Ovrino earnings > Withdraw, company account = Stripe).
/// Settled by the payout.paid / payout.failed webhooks.
export async function stripePayout(env: EnvReader, input: PayoutInput, fetchImpl: typeof fetch = fetch): Promise<{ payoutRef: string; status: string }> {
  const payout = await stripeApi(env, fetchImpl)('/payouts', 'POST', {
    amount: toCentavos(input.amount),
    currency: input.currency.toLowerCase(),
    description: input.description.slice(0, 255),
    metadata: { withdrawal_id: input.withdrawalId },
  }, `ovrino-payout-${input.withdrawalId}`);
  return { payoutRef: String(payout.id), status: String(payout.status ?? 'pending') };
}
