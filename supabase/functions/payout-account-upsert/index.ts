// POST /functions/v1/payout-account-upsert   (signed-in owner)
// Body: { account_id?: uuid (edit; omit to add), make_primary?: boolean,
//         channel: 'bank'|'gcash'|'maya', bank_name, account_name, account_number }
// Owners keep one primary account plus up to two backups (16_payouts_v2.sql).
// Older clients that send no account_id / make_primary edit the primary
// account, and their schedule ('weekly'|'monthly') is saved as before.
// Live payment mode: the full number is encrypted (AES-256-GCM) with
// PAYOUT_ENCRYPTION_KEY, which exists only in Edge Function secrets. The
// database stores ciphertext + last 4 digits and cannot decrypt it.
// Demo payment mode: only masked details are stored, flagged simulated.
import { HttpError, fromDbError, json, readJson, requireString, serve } from '../_shared/http.ts';
import { adminClient, getSetting, requireUser } from '../_shared/supabase.ts';
import { encryptText } from '../_shared/crypto.ts';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

serve(async (req) => {
  if (req.method !== 'POST') throw new HttpError(405, 'METHOD_NOT_ALLOWED', 'Use POST.');
  const { user, client } = await requireUser(req);
  const body = await readJson(req);

  const channel = typeof body.channel === 'string' && ['bank', 'gcash', 'maya'].includes(body.channel) ? body.channel : 'bank';
  const bankName = requireString(body.bank_name, 'bank_name', 80);
  const accountName = requireString(body.account_name, 'account_name', 120);
  const digits = String(body.account_number ?? '').replace(/[^0-9]/g, '');
  const valid = channel === 'bank' ? digits.length >= 10 && digits.length <= 16 : /^(09\d{9}|639\d{9})$/.test(digits);
  if (!valid) {
    throw new HttpError(400, 'INVALID_INPUT', channel === 'bank'
      ? 'Enter a 10 to 16 digit account number.' : 'Enter the 11-digit mobile number of the wallet.');
  }
  if (body.account_id !== undefined && body.account_id !== null && !(typeof body.account_id === 'string' && UUID.test(body.account_id))) {
    throw new HttpError(400, 'INVALID_INPUT', 'account_id must be a payout account id.');
  }
  const last4 = digits.slice(-4);
  const masked = `${bankName} •••• ${last4}`;

  const admin = adminClient();
  const { data: me } = await admin.from('profiles').select('account_type, account_status').eq('id', user.id).maybeSingle();
  if (me?.account_type !== 'owner' || me?.account_status !== 'active') {
    throw new HttpError(403, 'OWNER_ONLY', 'Only active owner accounts have payout settings.');
  }

  const legacy = body.account_id === undefined && body.make_primary === undefined;
  let accountId: string | null = typeof body.account_id === 'string' ? body.account_id : null;
  if (legacy) {
    const { data: current } = await admin.from('owner_payout_accounts').select('id')
      .eq('owner_id', user.id).eq('is_default', true).maybeSingle();
    accountId = (current?.id as string | undefined) ?? null;
  }
  const makePrimary = legacy ? true : body.make_primary === true;

  const mode = await getSetting<string>('payment_mode', 'demo');
  let result: Record<string, unknown>;
  if (mode !== 'live') {
    const { data, error } = await client.rpc('save_payout_account', {
      p_account_id: accountId, p_channel: channel, p_bank_name: bankName, p_account_name: accountName,
      p_account_last4: last4, p_make_primary: makePrimary,
    });
    if (error) throw fromDbError(error);
    result = { ...(data as Record<string, unknown>), masked, encrypted: false };
  } else {
    const key = Deno.env.get('PAYOUT_ENCRYPTION_KEY');
    if (!key) throw new HttpError(503, 'PAYOUTS_NOT_CONFIGURED', 'Set the PAYOUT_ENCRYPTION_KEY secret before saving live payout accounts.');
    const ciphertext = await encryptText(digits, key);
    const { data, error } = await admin.rpc('save_payout_account_secure_v2', {
      p_owner_id: user.id, p_account_id: accountId, p_channel: channel, p_bank_name: bankName, p_account_name: accountName,
      p_account_last4: last4, p_make_primary: makePrimary, p_ciphertext: ciphertext, p_key_version: 1,
    });
    if (error) throw fromDbError(error);
    result = { ...(data as Record<string, unknown>), masked, encrypted: true };
  }

  if (legacy && (body.schedule === 'weekly' || body.schedule === 'monthly' || body.schedule === 'manual')) {
    const { error } = await client.rpc('set_payout_schedule', { p_schedule: body.schedule });
    if (error) throw fromDbError(error);
  }
  return json(result);
});
