// Provider-independent payment contracts. Booking logic only talks to a
// PaymentAdapter; adding a provider means adding one adapter file.

export type TxStatus = 'pending' | 'processing' | 'succeeded' | 'failed' | 'canceled' | 'expired';

export interface CheckoutInput {
  transactionId: string;   // our payment_transactions.id (sent to the provider as metadata)
  bookingRef: string;      // OVR-xxxxx
  amount: number;          // PHP, two decimals
  currency: string;
  methodType: string;      // gcash | maya | card | online_banking | qrph | grab_pay | other
  description: string;
  successUrl: string;
  cancelUrl: string;
  expiresInSeconds: number;
  customerEmail?: string | null;
}

export interface CheckoutResult {
  providerRef: string;           // e.g. PayMongo checkout session id (cs_…)
  checkoutUrl: string | null;    // where the renter pays
  status: TxStatus;
}

export interface StatusResult {
  status: TxStatus;
  paymentRef?: string | null;    // e.g. PayMongo payment id (pay_…), needed for refunds
  amount?: number | null;
}

export interface RefundInput {
  paymentRef: string;
  amount: number;
  reason: string;                // our reason: decline | cancellation | deposit_release | dispute | admin | late_payment
  idempotencyKey: string;
  currency: string;
}

export interface RefundResult {
  refundRef: string;
  status: 'processing' | 'succeeded' | 'failed';
}

export type WebhookKind = 'payment_succeeded' | 'payment_failed' | 'checkout_expired' | 'refund_update' | 'payout_update' | 'ignored';

export interface WebhookEvent {
  eventId: string;
  type: string;
  kind: WebhookKind;
  livemode?: boolean;
  providerRef?: string | null;
  paymentRef?: string | null;
  amount?: number | null;
  transactionId?: string | null;
  refunds?: Array<{ refundRef: string; status: 'processing' | 'succeeded' | 'failed' }>;
  // A company withdrawal sent by the provider (Stripe payouts).
  payout?: { payoutRef: string; status: 'paid' | 'failed'; failureMessage?: string | null };
}

export interface PaymentAdapter {
  id: string;
  createCheckout(input: CheckoutInput): Promise<CheckoutResult>;
  getStatus(providerRef: string): Promise<StatusResult>;
  cancel(providerRef: string): Promise<void>;
  refund(input: RefundInput): Promise<RefundResult>;
  verifyWebhook(headers: Headers, rawBody: string): Promise<boolean>;
  parseWebhook(rawBody: string): WebhookEvent;
  sanitize(rawBody: string): Record<string, unknown>;   // minimal, PII-free copy for the webhook log
}

export class ProviderError extends Error {
  status: number;
  constructor(message: string, status = 502) {
    super(message);
    this.status = status;
  }
}

export type EnvReader = (name: string) => string | undefined;
