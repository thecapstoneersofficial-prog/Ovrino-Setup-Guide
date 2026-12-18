// Sends pending (non-simulated) refunds of one booking to its payment provider.
// Simulated refunds are already completed inside the database.
// Safe to call repeatedly: provider errors leave the refund pending for a retry.
import type { SupabaseClient } from 'jsr:@supabase/supabase-js@2';
import { getAdapter } from './index.ts';

export interface RefundOutcome {
  refund_id: string;
  amount: number;
  status: string;
  note?: string;
}

export async function processPendingRefunds(admin: SupabaseClient, bookingId: string): Promise<RefundOutcome[]> {
  const { data: refunds, error } = await admin
    .from('payment_refunds')
    .select('id, amount, reason, idempotency_key, transaction_id')
    .eq('booking_id', bookingId)
    .eq('status', 'pending')
    .eq('is_simulated', false);
  if (error) throw error;

  const outcomes: RefundOutcome[] = [];
  for (const r of refunds ?? []) {
    const { data: tx } = await admin
      .from('payment_transactions')
      .select('provider, provider_payment_ref, currency')
      .eq('id', r.transaction_id)
      .single();
    if (!tx?.provider_payment_ref) {
      outcomes.push({ refund_id: r.id, amount: Number(r.amount), status: 'pending', note: 'Waiting for the provider payment reference.' });
      continue;
    }
    try {
      const result = await getAdapter(tx.provider).refund({
        paymentRef: tx.provider_payment_ref,
        amount: Number(r.amount),
        reason: r.reason,
        idempotencyKey: r.idempotency_key,
        currency: tx.currency,
      });
      await admin.rpc('record_refund_result', {
        p_refund_id: r.id, p_status: result.status, p_provider_refund_ref: result.refundRef, p_message: null,
      });
      outcomes.push({ refund_id: r.id, amount: Number(r.amount), status: result.status });
    } catch (e) {
      console.error('Refund attempt failed; it stays pending for a retry', r.id, e);
      outcomes.push({ refund_id: r.id, amount: Number(r.amount), status: 'pending', note: 'Provider error. Retry later.' });
    }
  }
  return outcomes;
}
