// POST /functions/v1/payments-initiate   (signed-in renter)
// Body: { listing_id, start_at, end_at, quantity, fulfillment, notes, method, idempotency_key }
// Demo payment mode: simulated checkout in the database (no credentials needed).
// Live payment mode: atomic stock hold → payment row → provider checkout URL.
// Prices are always computed on the server; client amounts are never used.
import { HttpError, fromDbError, json, optionalString, readJson, requireString, requireUuid, serve } from '../_shared/http.ts';
import { SUPABASE_URL, adminClient, getSetting, requireUser } from '../_shared/supabase.ts';
import { getAdapter, liveProvider, normalizeMethod } from '../_shared/payments/index.ts';
import { demoCheckout, type CheckoutRequest } from '../_shared/payments/demo.ts';

function parse(body: Record<string, unknown>): CheckoutRequest {
  const start = requireString(body.start_at, 'start_at', 40);
  const end = typeof body.end_at === 'string' && body.end_at ? body.end_at : start;
  if (Number.isNaN(Date.parse(start)) || Number.isNaN(Date.parse(end))) {
    throw new HttpError(400, 'INVALID_DATES', 'start_at and end_at must be ISO dates.');
  }
  const quantity = Number.parseInt(String(body.quantity ?? 1), 10);
  const key = requireString(body.idempotency_key, 'idempotency_key', 100);
  if (key.length < 8) throw new HttpError(400, 'INVALID_INPUT', 'idempotency_key needs at least 8 characters.');
  return {
    listing_id: requireUuid(body.listing_id, 'listing_id'),
    start_at: start,
    end_at: end,
    quantity: Number.isFinite(quantity) && quantity > 0 ? quantity : 1,
    fulfillment: requireString(body.fulfillment, 'fulfillment', 60),
    notes: optionalString(body.notes, 1000) ?? '',
    method: requireString(body.method, 'method', 60),
    idempotency_key: key,
  };
}

serve(async (req) => {
  if (req.method !== 'POST') throw new HttpError(405, 'METHOD_NOT_ALLOWED', 'Use POST.');
  const { user, client } = await requireUser(req);
  const input = parse(await readJson(req));

  const mode = await getSetting<string>('payment_mode', 'demo');
  if (mode !== 'live') return json(await demoCheckout(client, input));

  // ---- Live payments ----------------------------------------------------------
  const provider = liveProvider();
  const adapter = getAdapter(provider);           // throws PAYMENTS_NOT_CONFIGURED when unset
  const admin = adminClient();

  // Idempotency: the same key returns the same checkout.
  const replay = await admin.from('payment_transactions')
    .select('id, status, checkout_url, expires_at, booking_id, bookings(reference_code, status, total_due)')
    .eq('payer_id', user.id).eq('idempotency_key', input.idempotency_key).maybeSingle();
  if (replay.data) {
    const b = replay.data.bookings as unknown as { reference_code: string; status: string; total_due: number } | null;
    return json({
      booking_id: replay.data.booking_id, reference_code: b?.reference_code, transaction_id: replay.data.id,
      status: replay.data.status, booking_status: b?.status, checkout_url: replay.data.checkout_url,
      expires_at: replay.data.expires_at, total_due: b?.total_due, is_simulated: false, replayed: true, mode: 'live',
    });
  }

  // Atomic stock hold (capacity trigger) with server-side pricing.
  const hold = await admin.rpc('create_booking_hold_for', {
    p_renter_id: user.id, p_listing_id: input.listing_id, p_start_at: input.start_at, p_end_at: input.end_at,
    p_quantity: input.quantity, p_fulfillment: input.fulfillment, p_notes: input.notes,
  });
  if (hold.error) throw fromDbError(hold.error);
  const booking = hold.data as {
    id: string; reference_code: string; owner_id: string; total_due: number; currency: string;
    hold_expires_at: string; listing_id: string;
  };

  const methodType = normalizeMethod(input.method);
  const inserted = await admin.from('payment_transactions').insert({
    booking_id: booking.id, payer_id: user.id, owner_id: booking.owner_id, provider, method_type: methodType,
    amount: booking.total_due, currency: booking.currency, status: 'pending', idempotency_key: input.idempotency_key,
    is_simulated: false, expires_at: booking.hold_expires_at, metadata: { method_label: input.method.slice(0, 60) },
  }).select('id').single();
  if (inserted.error) throw fromDbError(inserted.error);
  const txId = inserted.data.id as string;

  const { data: listing } = await admin.from('listings').select('title').eq('id', booking.listing_id).single();
  const returnBase = Deno.env.get('APP_RETURN_URL') || `${SUPABASE_URL}/functions/v1/payments-return`;
  const holdSeconds = Math.max(60, Math.round((Date.parse(booking.hold_expires_at) - Date.now()) / 1000));

  try {
    const checkout = await adapter.createCheckout({
      transactionId: txId,
      bookingRef: booking.reference_code,
      amount: Number(booking.total_due),
      currency: booking.currency,
      methodType,
      description: `${listing?.title ?? 'Ovrino booking'} · ${booking.reference_code}`,
      successUrl: `${returnBase}?status=success&tx=${txId}`,
      cancelUrl: `${returnBase}?status=cancel&tx=${txId}`,
      expiresInSeconds: holdSeconds,
      customerEmail: user.email ?? null,
    });
    const update = await admin.from('payment_transactions')
      .update({ provider_checkout_ref: checkout.providerRef, checkout_url: checkout.checkoutUrl })
      .eq('id', txId);
    if (update.error) throw update.error;
    return json({
      booking_id: booking.id, reference_code: booking.reference_code, transaction_id: txId, status: 'pending',
      booking_status: 'pendingPayment', checkout_url: checkout.checkoutUrl, expires_at: booking.hold_expires_at,
      total_due: booking.total_due, is_simulated: false, replayed: false, mode: 'live',
    });
  } catch (e) {
    // Release the hold so the dates are free again; no money was taken.
    await admin.rpc('fail_booking_payment', {
      p_transaction_id: txId, p_status: 'failed', p_failure_code: 'checkout_create_failed',
      p_failure_message: String((e as Error)?.message ?? e).slice(0, 400),
    });
    throw new HttpError(502, 'PROVIDER_ERROR', 'The payment provider could not start checkout. No money was taken. Please try again.');
  }
});
