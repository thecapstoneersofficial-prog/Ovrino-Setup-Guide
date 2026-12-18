// POST /functions/v1/payments-cancel   (signed-in payer)
// Body: { transaction_id }
// Abandons an unpaid checkout: expires the provider session (best effort) and
// releases the stock hold immediately instead of waiting for it to time out.
import { HttpError, json, readJson, requireUuid, serve } from '../_shared/http.ts';
import { adminClient, requireUser } from '../_shared/supabase.ts';
import { getAdapter } from '../_shared/payments/index.ts';

serve(async (req) => {
  if (req.method !== 'POST') throw new HttpError(405, 'METHOD_NOT_ALLOWED', 'Use POST.');
  const { user } = await requireUser(req);
  const txId = requireUuid((await readJson(req)).transaction_id, 'transaction_id');
  const admin = adminClient();

  const { data: tx } = await admin.from('payment_transactions')
    .select('id, payer_id, provider, status, is_simulated, provider_checkout_ref').eq('id', txId).maybeSingle();
  if (!tx || tx.payer_id !== user.id) throw new HttpError(404, 'NOT_FOUND', 'Payment not found.');
  if (!['pending', 'processing'].includes(tx.status)) return json({ transaction_id: tx.id, status: tx.status, changed: false });

  if (!tx.is_simulated && tx.provider_checkout_ref) {
    try {
      await getAdapter(tx.provider).cancel(tx.provider_checkout_ref);
    } catch (e) {
      console.warn('Provider session could not be expired; the hold is released anyway', e);
    }
  }
  const result = await admin.rpc('fail_booking_payment', {
    p_transaction_id: tx.id, p_status: 'canceled', p_failure_code: 'canceled_by_renter', p_failure_message: 'Checkout canceled',
  });
  if (result.error) throw result.error;
  return json({ transaction_id: tx.id, status: 'canceled', changed: true });
});
