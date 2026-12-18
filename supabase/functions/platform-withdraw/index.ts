// POST /functions/v1/platform-withdraw   (super admin: settings.update)
// Body: { amount, note }
// Withdraws Ovrino's available earnings to the company account. The database
// checks the role, the balance and the account, and records the withdrawal
// (admin_withdraw_revenue). When payments are live and the company account is
// Stripe, a real Stripe payout then goes from the platform's Stripe balance to
// the bank on the buyer's own Stripe account; Stripe's payout webhooks settle it
// (payments-webhook?provider=stripe: payout.paid, payout.failed). Otherwise the
// record is all it takes: demo withdrawals are simulated, and live bank or GCash
// withdrawals wait for the owner to transfer and confirm them in the console.
import { HttpError, fromDbError, json, optionalString, readJson, serve } from '../_shared/http.ts';
import { adminClient, getSetting, requireUser } from '../_shared/supabase.ts';
import { env } from '../_shared/payments/index.ts';
import { stripePayout } from '../_shared/payments/stripe.ts';

interface Withdrawal { status: string; withdrawal_id: string; provider: string; amount: number }

serve(async (req) => {
  if (req.method !== 'POST') throw new HttpError(405, 'METHOD_NOT_ALLOWED', 'Use POST.');
  const { client } = await requireUser(req);
  const body = await readJson(req);
  const amount = Math.round(Number(body.amount) * 100) / 100;
  if (!Number.isFinite(amount) || amount <= 0) throw new HttpError(400, 'INVALID_INPUT', 'Enter an amount above zero.');
  const note = optionalString(body.note, 500) ?? '';

  // As the signed-in admin: the permission check, the balance and the record.
  const { data, error } = await client.rpc('admin_withdraw_revenue', { p_amount: amount, p_note: note });
  if (error) throw fromDbError(error);
  const w = data as Withdrawal;

  const mode = await getSetting<string>('payment_mode', 'demo');
  if (mode !== 'live' || w.provider !== 'stripe') return json({ ...w, provider_ref: null });

  const admin = adminClient();
  try {
    const payout = await stripePayout(env, {
      withdrawalId: w.withdrawal_id,
      amount: Number(w.amount),
      currency: 'PHP',
      description: `Ovrino earnings ${w.withdrawal_id.slice(0, 8)}`,
    });
    const saved = await admin.from('platform_withdrawals').update({ provider_ref: payout.payoutRef }).eq('id', w.withdrawal_id);
    if (saved.error) throw saved.error;
    return json({ ...w, provider_ref: payout.payoutRef });
  } catch (e) {
    // Nothing left Stripe: the amount goes back to Ovrino's available balance.
    const message = String((e as Error)?.message ?? e).slice(0, 300);
    await admin.rpc('record_platform_payout_result', {
      p_provider_ref: null, p_status: 'failed', p_message: message, p_withdrawal_id: w.withdrawal_id,
    });
    throw new HttpError(502, 'PROVIDER_ERROR', `Stripe could not send the payout: ${message}`);
  }
});
