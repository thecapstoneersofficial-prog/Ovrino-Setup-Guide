// POST /functions/v1/payments-status   (signed-in payer or owner)
// Body: { transaction_id } or { booking_ref }
// Returns the payment and booking status. For a pending live payment the payer's
// call re-checks with the provider (covers slow webhooks after a redirect).
import { HttpError, json, optionalString, readJson, serve } from '../_shared/http.ts';
import { adminClient, requireUser } from '../_shared/supabase.ts';
import { getAdapter } from '../_shared/payments/index.ts';

serve(async (req) => {
  const { user } = await requireUser(req);
  const body = await readJson(req);
  const txId = optionalString(body.transaction_id, 36);
  const ref = optionalString(body.booking_ref, 20);
  if (!txId && !ref) throw new HttpError(400, 'INVALID_INPUT', 'Send transaction_id or booking_ref.');
  const admin = adminClient();

  let query = admin.from('payment_transactions')
    .select('id, booking_id, payer_id, owner_id, provider, status, amount, is_simulated, provider_checkout_ref, checkout_url, bookings!inner(reference_code)')
    .order('created_at', { ascending: false })
    .limit(1);
  query = txId ? query.eq('id', txId) : query.eq('bookings.reference_code', ref as string);
  const { data: tx } = await query.maybeSingle();
  if (!tx || (tx.payer_id !== user.id && tx.owner_id !== user.id)) {
    throw new HttpError(404, 'NOT_FOUND', 'Payment not found.');
  }

  let status = tx.status as string;
  let note: string | undefined;
  if (!tx.is_simulated && ['pending', 'processing'].includes(status) && tx.provider_checkout_ref && tx.payer_id === user.id) {
    const result = await getAdapter(tx.provider).getStatus(tx.provider_checkout_ref);
    if (result.status === 'succeeded') {
      if (result.amount != null && Math.abs(Number(result.amount) - Number(tx.amount)) > 0.009) {
        note = 'The provider amount does not match this booking. Support will review it.';
        status = 'processing';
      } else {
        const confirmed = await admin.rpc('confirm_booking_payment', { p_transaction_id: tx.id, p_provider_payment_ref: result.paymentRef ?? null });
        if (confirmed.error) throw confirmed.error;
        status = 'succeeded';
      }
    } else if (result.status === 'expired' || result.status === 'failed') {
      await admin.rpc('fail_booking_payment', {
        p_transaction_id: tx.id, p_status: result.status, p_failure_code: `provider_${result.status}`, p_failure_message: null,
      });
      status = result.status;
    } else {
      status = result.status;
    }
  }

  const { data: booking } = await admin.from('bookings')
    .select('reference_code, status, payment_status').eq('id', tx.booking_id).single();
  return json({
    transaction_id: tx.id, status, reference_code: booking?.reference_code, booking_status: booking?.status,
    payment_status: booking?.payment_status, checkout_url: tx.checkout_url, is_simulated: tx.is_simulated, note,
  });
});
