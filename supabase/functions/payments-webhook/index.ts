// POST /functions/v1/payments-webhook?provider=stripe|paymongo|xendit   (called by the provider)
// No user session: every request must carry a valid provider signature.
// Each event is stored once (idempotent); amounts are checked against our record.
import { HttpError, UUID_RE, json, serve } from '../_shared/http.ts';
import { adminClient } from '../_shared/supabase.ts';
import { getAdapter } from '../_shared/payments/index.ts';
import type { WebhookEvent } from '../_shared/payments/types.ts';
import type { SupabaseClient } from 'jsr:@supabase/supabase-js@2';

interface TxRow { id: string; amount: number; status: string }

async function findTransaction(admin: SupabaseClient, provider: string, ev: WebhookEvent): Promise<TxRow | null> {
  if (ev.transactionId && UUID_RE.test(ev.transactionId)) {
    const { data } = await admin.from('payment_transactions').select('id, amount, status')
      .eq('id', ev.transactionId).eq('provider', provider).maybeSingle();
    if (data) return data as TxRow;
  }
  if (ev.providerRef) {
    const { data } = await admin.from('payment_transactions').select('id, amount, status')
      .eq('provider', provider).eq('provider_checkout_ref', ev.providerRef).maybeSingle();
    if (data) return data as TxRow;
  }
  return null;
}

serve(async (req) => {
  if (req.method !== 'POST') throw new HttpError(405, 'METHOD_NOT_ALLOWED', 'Use POST.');
  const provider = (new URL(req.url).searchParams.get('provider') ?? Deno.env.get('PAYMENT_PROVIDER') ?? '').toLowerCase();
  const rawBody = await req.text();

  let adapter;
  try {
    adapter = getAdapter(provider);
  } catch {
    return json({ error: 'unknown provider' }, 400);
  }
  if (!(await adapter.verifyWebhook(req.headers, rawBody))) {
    console.warn('Rejected webhook with an invalid signature', provider);
    return json({ error: 'invalid signature' }, 401);
  }

  const event = adapter.parseWebhook(rawBody);
  if (!event.eventId) return json({ error: 'missing event id' }, 400);
  const admin = adminClient();

  const recorded = await admin.rpc('record_webhook_event', {
    p_provider: provider, p_event_id: event.eventId, p_event_type: event.type,
    p_signature_valid: true, p_payload: adapter.sanitize(rawBody),
  });
  if (recorded.error) throw recorded.error;
  const rec = recorded.data as { id: string; duplicate: boolean; processed: boolean };
  if (rec.duplicate && rec.processed) return json({ received: true, duplicate: true });

  let problem: string | null = null;
  try {
    if (event.kind === 'payment_succeeded') {
      const tx = await findTransaction(admin, provider, event);
      if (!tx) {
        problem = 'No matching transaction for this event.';
      } else if (event.amount != null && Math.abs(Number(event.amount) - Number(tx.amount)) > 0.009) {
        problem = `Amount mismatch: provider says ${event.amount}, Ovrino expected ${tx.amount}. Not confirmed.`;
      } else {
        const confirmed = await admin.rpc('confirm_booking_payment', {
          p_transaction_id: tx.id, p_provider_payment_ref: event.paymentRef ?? null,
        });
        if (confirmed.error) throw confirmed.error;
      }
    } else if (event.kind === 'checkout_expired' || event.kind === 'payment_failed') {
      const tx = await findTransaction(admin, provider, event);
      if (tx) {
        const failed = await admin.rpc('fail_booking_payment', {
          p_transaction_id: tx.id, p_status: event.kind === 'checkout_expired' ? 'expired' : 'failed',
          p_failure_code: event.type, p_failure_message: 'Reported by the payment provider',
        });
        if (failed.error) throw failed.error;
      }
    } else if (event.kind === 'payout_update' && event.payout?.payoutRef) {
      // A company withdrawal (Ovrino earnings) sent as a Stripe payout.
      const settled = await admin.rpc('record_platform_payout_result', {
        p_provider_ref: event.payout.payoutRef, p_status: event.payout.status, p_message: event.payout.failureMessage ?? null,
      });
      if (settled.error) throw settled.error;
      if (settled.data === false) problem = 'No processing withdrawal matches this payout.';
    } else if (event.kind === 'refund_update') {
      for (const r of event.refunds ?? []) {
        const { data: refund } = await admin.from('payment_refunds').select('id')
          .eq('provider_refund_ref', r.refundRef).maybeSingle();
        if (refund) {
          const result = await admin.rpc('record_refund_result', {
            p_refund_id: refund.id, p_status: r.status, p_provider_refund_ref: r.refundRef, p_message: null,
          });
          if (result.error) throw result.error;
        }
      }
    }
  } catch (e) {
    // Transient failure: record it, leave the event unprocessed and ask the provider to retry.
    const message = String((e as Error)?.message ?? e);
    await admin.rpc('mark_webhook_event_processed', { p_event_row_id: rec.id, p_error: message });
    console.error('Webhook processing failed', provider, event.eventId, message);
    return json({ received: true, processed: false }, 500);
  }

  await admin.rpc('mark_webhook_event_processed', { p_event_row_id: rec.id, p_error: problem });
  return json({ received: true, processed: problem === null, note: problem ?? undefined });
});
