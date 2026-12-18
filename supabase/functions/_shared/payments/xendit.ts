// Xendit adapter: documented STUB built on Xendit Invoices. Checkout, status,
// cancel and webhooks are implemented; refunds are not wired yet (they depend
// on the payment channel). Test with your own Xendit test keys before using it.
//   XENDIT_SECRET_KEY       xnd_development_… / xnd_production_…
//   XENDIT_CALLBACK_TOKEN   "Callback verification token" from the Xendit dashboard
// Webhook URL: <SUPABASE_URL>/functions/v1/payments-webhook?provider=xendit
import { timingSafeEqual } from '../crypto.ts';
import {
  ProviderError,
  type CheckoutInput, type CheckoutResult, type EnvReader, type PaymentAdapter,
  type RefundResult, type StatusResult, type WebhookEvent,
} from './types.ts';

const API = 'https://api.xendit.co';

// deno-lint-ignore no-explicit-any
type Json = any;

export function xenditAdapter(env: EnvReader, fetchImpl: typeof fetch = fetch): PaymentAdapter {
  const secretKey = (): string => {
    const key = env('XENDIT_SECRET_KEY');
    if (!key) throw new ProviderError('XENDIT_SECRET_KEY is not set.', 503);
    return key;
  };

  const channels = (methodType: string): string[] | undefined => ({
    gcash: ['GCASH'], maya: ['PAYMAYA'], card: ['CREDIT_CARD'], online_banking: ['DD_BPI', 'DD_UBP'],
    grab_pay: ['GRABPAY'], qrph: ['QRPH'],
  } as Record<string, string[]>)[methodType];

  async function api(path: string, method: string, body?: unknown): Promise<Json> {
    const response = await fetchImpl(API + path, {
      method,
      headers: { Authorization: 'Basic ' + btoa(secretKey() + ':'), 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const payload = await response.json().catch(() => ({}));
    if (!response.ok) throw new ProviderError(payload?.message ?? `Xendit request failed (${response.status}).`, response.status >= 500 ? 502 : 400);
    return payload;
  }

  const statusOf = (s: string | undefined): StatusResult['status'] =>
    s === 'PAID' || s === 'SETTLED' ? 'succeeded' : s === 'EXPIRED' ? 'expired' : 'pending';

  return {
    id: 'xendit',

    async createCheckout(input: CheckoutInput): Promise<CheckoutResult> {
      const invoice = await api('/v2/invoices', 'POST', {
        external_id: input.transactionId,
        amount: input.amount,
        currency: input.currency,
        description: input.description.slice(0, 255),
        invoice_duration: input.expiresInSeconds,
        success_redirect_url: input.successUrl,
        failure_redirect_url: input.cancelUrl,
        payment_methods: channels(input.methodType),
        metadata: { booking_ref: input.bookingRef },
      });
      return { providerRef: invoice.id, checkoutUrl: invoice.invoice_url ?? null, status: 'pending' };
    },

    async getStatus(providerRef: string): Promise<StatusResult> {
      const invoice = await api(`/v2/invoices/${encodeURIComponent(providerRef)}`, 'GET');
      return { status: statusOf(invoice.status), paymentRef: invoice.payment_id ?? invoice.id, amount: invoice.paid_amount ?? invoice.amount };
    },

    async cancel(providerRef: string): Promise<void> {
      await api(`/invoices/${encodeURIComponent(providerRef)}/expire!`, 'POST');
    },

    refund(): Promise<RefundResult> {
      return Promise.reject(new ProviderError(
        'Xendit refunds are not wired yet. Refund from the Xendit dashboard, then record it with record_refund_result.', 501));
    },

    // Xendit signs callbacks with a static verification token header.
    verifyWebhook(headers: Headers): Promise<boolean> {
      const expected = env('XENDIT_CALLBACK_TOKEN');
      const provided = headers.get('x-callback-token');
      return Promise.resolve(Boolean(expected && provided && timingSafeEqual(expected, provided)));
    },

    parseWebhook(rawBody: string): WebhookEvent {
      const invoice = JSON.parse(rawBody) ?? {};
      const status = statusOf(invoice.status);
      const base = { eventId: `${invoice.id}:${invoice.status}`, type: `invoice.${String(invoice.status ?? 'unknown').toLowerCase()}` };
      if (status === 'succeeded') {
        return { ...base, kind: 'payment_succeeded', providerRef: invoice.id, paymentRef: invoice.payment_id ?? invoice.id,
                 amount: invoice.paid_amount ?? invoice.amount ?? null, transactionId: invoice.external_id ?? null };
      }
      if (status === 'expired') return { ...base, kind: 'checkout_expired', providerRef: invoice.id, transactionId: invoice.external_id ?? null };
      return { ...base, kind: 'ignored' };
    },

    sanitize(rawBody: string): Record<string, unknown> {
      try {
        const i = JSON.parse(rawBody) ?? {};
        return { id: i.id, external_id: i.external_id, status: i.status, amount: i.amount, paid_amount: i.paid_amount,
                 payment_method: i.payment_method, payment_channel: i.payment_channel };
      } catch {
        return { unparsable: true };
      }
    },
  };
}
