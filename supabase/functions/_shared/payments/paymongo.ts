// PayMongo adapter (reference production adapter for the Philippines).
// Uses Checkout Sessions, so GCash, Maya, cards and online banking all go
// through PayMongo's hosted page. Requires the BUYER'S PayMongo account:
//   PAYMONGO_SECRET_KEY      sk_test_… (testing) or sk_live_… (after activation)
//   PAYMONGO_WEBHOOK_SECRET  whsk_… from the webhook you register for
//                            <SUPABASE_URL>/functions/v1/payments-webhook?provider=paymongo
// Optional: PAYMONGO_BANK_METHODS (comma list) to match the banks enabled on the account.
import { hmacSha256Hex, timingSafeEqual } from '../crypto.ts';
import {
  ProviderError,
  type CheckoutInput, type CheckoutResult, type EnvReader, type PaymentAdapter,
  type RefundInput, type RefundResult, type StatusResult, type WebhookEvent,
} from './types.ts';

const API = 'https://api.paymongo.com/v1';
const REPLAY_WINDOW_SECONDS = 1800;

const toCentavos = (php: number): number => Math.round(php * 100);

// deno-lint-ignore no-explicit-any
type Json = any;

export function paymongoAdapter(env: EnvReader, fetchImpl: typeof fetch = fetch): PaymentAdapter {
  const secretKey = (): string => {
    const key = env('PAYMONGO_SECRET_KEY');
    if (!key) throw new ProviderError('PAYMONGO_SECRET_KEY is not set.', 503);
    return key;
  };

  const methodTypes = (methodType: string): string[] => {
    const banks = (env('PAYMONGO_BANK_METHODS') ?? 'dob,brankas_bdo,brankas_landbank,brankas_metrobank')
      .split(',').map((s) => s.trim()).filter(Boolean);
    switch (methodType) {
      case 'gcash': return ['gcash'];
      case 'maya': return ['paymaya'];
      case 'card': return ['card'];
      case 'online_banking': return banks;
      case 'qrph': return ['qrph'];
      case 'grab_pay': return ['grab_pay'];
      default: return ['gcash', 'paymaya', 'card'];
    }
  };

  async function api(path: string, method: string, body?: unknown): Promise<Json> {
    const response = await fetchImpl(API + path, {
      method,
      headers: {
        Authorization: 'Basic ' + btoa(secretKey() + ':'),
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const payload = await response.json().catch(() => ({}));
    if (!response.ok) {
      const detail = payload?.errors?.[0]?.detail ?? `PayMongo request failed (${response.status}).`;
      throw new ProviderError(detail, response.status >= 500 ? 502 : 400);
    }
    return payload;
  }

  const refundReason = (reason: string): string =>
    reason === 'dispute' || reason === 'admin' ? 'others' : 'requested_by_customer';

  return {
    id: 'paymongo',

    async createCheckout(input: CheckoutInput): Promise<CheckoutResult> {
      const body = {
        data: {
          attributes: {
            line_items: [{
              currency: input.currency,
              amount: toCentavos(input.amount),
              name: `Ovrino booking ${input.bookingRef}`,
              quantity: 1,
              description: input.description.slice(0, 255),
            }],
            payment_method_types: methodTypes(input.methodType),
            success_url: input.successUrl,
            cancel_url: input.cancelUrl,
            description: input.description.slice(0, 255),
            reference_number: input.bookingRef,
            send_email_receipt: false,
            show_description: true,
            show_line_items: true,
            metadata: { transaction_id: input.transactionId, booking_ref: input.bookingRef },
          },
        },
      };
      const payload = await api('/checkout_sessions', 'POST', body);
      return { providerRef: payload.data.id, checkoutUrl: payload.data.attributes.checkout_url ?? null, status: 'pending' };
    },

    async getStatus(providerRef: string): Promise<StatusResult> {
      const payload = await api(`/checkout_sessions/${encodeURIComponent(providerRef)}`, 'GET');
      const attrs = payload?.data?.attributes ?? {};
      const paid = (attrs.payments ?? []).find((p: Json) => p?.attributes?.status === 'paid');
      if (paid) return { status: 'succeeded', paymentRef: paid.id, amount: paid.attributes.amount / 100 };
      if (attrs.status === 'expired') return { status: 'expired' };
      if (attrs.payment_intent?.attributes?.status === 'processing') return { status: 'processing' };
      return { status: 'pending' };
    },

    async cancel(providerRef: string): Promise<void> {
      await api(`/checkout_sessions/${encodeURIComponent(providerRef)}/expire`, 'POST');
    },

    async refund(input: RefundInput): Promise<RefundResult> {
      const payload = await api('/refunds', 'POST', {
        data: {
          attributes: {
            amount: toCentavos(input.amount),
            payment_id: input.paymentRef,
            reason: refundReason(input.reason),
            notes: `Ovrino ${input.reason} ${input.idempotencyKey}`.slice(0, 255),
          },
        },
      });
      const status = payload?.data?.attributes?.status;
      return { refundRef: payload.data.id, status: status === 'succeeded' ? 'succeeded' : status === 'failed' ? 'failed' : 'processing' };
    },

    // Paymongo-Signature: t=<unix>,te=<hmac for test events>,li=<hmac for live events>
    // HMAC-SHA256(webhook secret, `${t}.${raw body}`), compared in constant time.
    async verifyWebhook(headers: Headers, rawBody: string): Promise<boolean> {
      const secret = env('PAYMONGO_WEBHOOK_SECRET');
      const header = headers.get('paymongo-signature');
      if (!secret || !header) return false;
      const parts: Record<string, string> = {};
      for (const pair of header.split(',')) {
        const i = pair.indexOf('=');
        if (i > 0) parts[pair.slice(0, i).trim()] = pair.slice(i + 1).trim();
      }
      const t = Number(parts.t);
      if (!Number.isFinite(t) || Math.abs(Date.now() / 1000 - t) > REPLAY_WINDOW_SECONDS) return false;
      let livemode = false;
      try {
        livemode = Boolean(JSON.parse(rawBody)?.data?.attributes?.livemode);
      } catch {
        return false;
      }
      // A live secret key never accepts test-mode events, and vice versa.
      const key = env('PAYMONGO_SECRET_KEY') ?? '';
      if ((key.startsWith('sk_live_') && !livemode) || (key.startsWith('sk_test_') && livemode)) return false;
      const provided = livemode ? parts.li : parts.te;
      if (!provided) return false;
      const expected = await hmacSha256Hex(secret, `${parts.t}.${rawBody}`);
      return timingSafeEqual(expected, provided.toLowerCase());
    },

    parseWebhook(rawBody: string): WebhookEvent {
      const event = JSON.parse(rawBody)?.data ?? {};
      const attrs = event.attributes ?? {};
      const type: string = attrs.type ?? 'unknown';
      const resource = attrs.data ?? {};
      const ra = resource.attributes ?? {};
      const base = { eventId: String(event.id ?? ''), type, livemode: Boolean(attrs.livemode) };

      if (type === 'checkout_session.payment.paid') {
        const payments: Json[] = ra.payments ?? [];
        const pay = payments.find((p) => p?.attributes?.status === 'paid') ?? payments[0];
        return {
          ...base,
          kind: 'payment_succeeded',
          providerRef: resource.id ?? null,
          paymentRef: pay?.id ?? null,
          amount: pay?.attributes?.amount != null ? pay.attributes.amount / 100 : null,
          transactionId: ra.metadata?.transaction_id ?? null,
        };
      }
      if (type === 'payment.refunded' || type === 'payment.refund.updated' || type === 'refund.updated') {
        const list: Json[] = resource.type === 'refund' ? [resource] : (ra.refunds ?? []);
        const refunds = list
          .filter((r) => r?.id)
          .map((r) => {
            const s = r.attributes?.status;
            return { refundRef: String(r.id), status: (s === 'succeeded' ? 'succeeded' : s === 'failed' ? 'failed' : 'processing') as 'processing' | 'succeeded' | 'failed' };
          });
        return { ...base, kind: 'refund_update', refunds };
      }
      return { ...base, kind: 'ignored' };
    },

    sanitize(rawBody: string): Record<string, unknown> {
      try {
        const event = JSON.parse(rawBody)?.data ?? {};
        const resource = event.attributes?.data ?? {};
        const ra = resource.attributes ?? {};
        return {
          id: event.id, type: event.attributes?.type, livemode: event.attributes?.livemode,
          resource: {
            id: resource.id, type: resource.type, status: ra.status,
            reference_number: ra.reference_number, metadata: ra.metadata ?? null,
            payments: (ra.payments ?? []).map((p: Json) => ({ id: p.id, status: p.attributes?.status, amount: p.attributes?.amount })),
          },
        };
      } catch {
        return { unparsable: true };
      }
    },
  };
}
