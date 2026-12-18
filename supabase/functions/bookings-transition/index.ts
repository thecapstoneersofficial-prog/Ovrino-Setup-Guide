// POST /functions/v1/bookings-transition   (signed-in booking party)
// Body: { action, booking_ref, ...fields }
//   action = transition         { to_status, reason }                 accept / decline / cancel / …
//            handover           { accessories_complete, condition_text, checklist, photo_paths }
//            request_return     { checklist, photo_paths }
//            complete_inspection{ accessories_complete, condition_text, damage_notes, deduction, photo_paths }
//            complete_service   { checklist }
//            process_refunds    {}  (retry pending live refunds)
// The database function runs AS THE CALLER (actor rules + RLS), then any refund
// it created is sent to the live payment provider. Simulated refunds are already done.
import { HttpError, fromDbError, json, readJson, requireString, serve } from '../_shared/http.ts';
import { adminClient, requireUser } from '../_shared/supabase.ts';
import { processPendingRefunds } from '../_shared/payments/refunds.ts';

const asBool = (v: unknown, d: boolean): boolean => (typeof v === 'boolean' ? v : d);
const asText = (v: unknown, max: number): string => (typeof v === 'string' ? v.slice(0, max) : '');
const asPaths = (v: unknown): string[] => (Array.isArray(v) ? v.filter((p) => typeof p === 'string').slice(0, 10) : []);
const asObject = (v: unknown): Record<string, unknown> => (v && typeof v === 'object' && !Array.isArray(v) ? v as Record<string, unknown> : {});

serve(async (req) => {
  if (req.method !== 'POST') throw new HttpError(405, 'METHOD_NOT_ALLOWED', 'Use POST.');
  const { user, client } = await requireUser(req);
  const body = await readJson(req);
  const action = typeof body.action === 'string' ? body.action : 'transition';
  const ref = requireString(body.booking_ref, 'booking_ref', 20);

  let rpc: string | null = null;
  let args: Record<string, unknown> = {};
  switch (action) {
    case 'transition':
      rpc = 'transition_booking';
      args = { p_booking_ref: ref, p_to_status: requireString(body.to_status, 'to_status', 30), p_reason: asText(body.reason, 500) || null };
      break;
    case 'handover':
      rpc = 'confirm_handover';
      args = { p_booking_ref: ref, p_accessories_complete: asBool(body.accessories_complete, true),
               p_condition_text: asText(body.condition_text, 120), p_checklist: asObject(body.checklist), p_photo_paths: asPaths(body.photo_paths) };
      break;
    case 'request_return':
      rpc = 'request_return';
      args = { p_booking_ref: ref, p_checklist: asObject(body.checklist), p_photo_paths: asPaths(body.photo_paths) };
      break;
    case 'complete_inspection':
      rpc = 'complete_return_inspection';
      args = { p_booking_ref: ref, p_accessories_complete: asBool(body.accessories_complete, true),
               p_condition_text: asText(body.condition_text, 120), p_damage_notes: asText(body.damage_notes, 2000),
               p_deduction: Number(body.deduction ?? 0) || 0, p_photo_paths: asPaths(body.photo_paths) };
      break;
    case 'complete_service':
      rpc = 'complete_service';
      args = { p_booking_ref: ref, p_checklist: asObject(body.checklist) };
      break;
    case 'process_refunds':
      break;
    default:
      throw new HttpError(400, 'INVALID_INPUT', 'Unknown action.');
  }

  let result: Record<string, unknown> = {};
  if (rpc) {
    const { data, error } = await client.rpc(rpc, args);
    if (error) throw fromDbError(error);
    result = data as Record<string, unknown>;
  }

  const admin = adminClient();
  const { data: booking } = await admin.from('bookings').select('id, renter_id, owner_id').eq('reference_code', ref).maybeSingle();
  if (!booking || (booking.renter_id !== user.id && booking.owner_id !== user.id)) {
    throw new HttpError(404, 'NOT_FOUND', 'Booking not found.');
  }
  const refunds = await processPendingRefunds(admin, booking.id);
  return json({ ...result, refunds });
});
