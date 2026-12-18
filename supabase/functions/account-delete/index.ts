// POST /functions/v1/account-delete   (signed-in user)
// Body: { confirm: "DELETE" }
// In-app account deletion (Apple App Review 5.1.1(v)):
//   1. prepare_account_deletion() refuses while bookings are open, removes
//      personal data and anonymizes the profile.
//   2. Personal files are deleted (avatar, storefront media, ID documents).
//   3. No booking/payment history → the auth user is deleted.
//      History exists → the auth user is soft-deleted (cannot sign in, email
//      and phone are scrubbed) so financial records stay complete.
import { HttpError, fromDbError, json, readJson, serve } from '../_shared/http.ts';
import { adminClient, requireUser } from '../_shared/supabase.ts';
import type { SupabaseClient } from 'jsr:@supabase/supabase-js@2';

// Removes every file under `folder`, including subfolders (the app stores
// listing photos under <user>/<listing>/ and storefront media under
// <user>/logo/ and <user>/cover/).
async function removeFolder(admin: SupabaseClient, bucket: string, folder: string, depth = 0): Promise<number> {
  let removed = 0;
  for (let page = 0; page < 50; page++) {
    const { data } = await admin.storage.from(bucket).list(folder, { limit: 1000 });
    const entries = data ?? [];
    const files = entries.filter((f) => f.id).map((f) => `${folder}/${f.name}`);
    const folders = entries.filter((f) => !f.id).map((f) => `${folder}/${f.name}`);
    if (depth < 4) {
      for (const sub of folders) removed += await removeFolder(admin, bucket, sub, depth + 1);
    }
    if (files.length > 0) {
      await admin.storage.from(bucket).remove(files);
      removed += files.length;
    }
    if (files.length < 1000) break;
  }
  return removed;
}

serve(async (req) => {
  if (req.method !== 'POST') throw new HttpError(405, 'METHOD_NOT_ALLOWED', 'Use POST.');
  const { user } = await requireUser(req);
  const body = await readJson(req);
  if (body.confirm !== 'DELETE') {
    throw new HttpError(400, 'CONFIRM_REQUIRED', 'Send {"confirm":"DELETE"} to delete this account.');
  }
  const admin = adminClient();

  const prepared = await admin.rpc('prepare_account_deletion', { p_user_id: user.id });
  if (prepared.error) throw fromDbError(prepared.error);
  const plan = prepared.data as { hard_delete: boolean; kept_records: boolean };

  let filesRemoved = 0;
  for (const bucket of ['avatars', 'storefront-media', 'identity-documents']) {
    filesRemoved += await removeFolder(admin, bucket, user.id);
  }
  if (plan.hard_delete) {
    filesRemoved += await removeFolder(admin, 'listing-images', user.id);
    const { error } = await admin.auth.admin.deleteUser(user.id);
    if (error) throw new HttpError(500, 'DELETE_FAILED', error.message);
  } else {
    const { error } = await admin.auth.admin.deleteUser(user.id, true);
    if (error) throw new HttpError(500, 'DELETE_FAILED', error.message);
  }
  return json({ deleted: true, mode: plan.hard_delete ? 'deleted' : 'anonymized', kept_booking_records: plan.kept_records, files_removed: filesRemoved });
});
