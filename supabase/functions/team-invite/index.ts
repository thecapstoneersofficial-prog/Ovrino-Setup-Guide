// POST /functions/v1/team-invite   (super admin: admins.manage)
// Body: { action: "invite", email, role }  or  { action: "resend", invitation_id }
//       or { action: "check" }: is email set up? (checks the key; sends nothing)
//
// Adds people to the admin team by email invitation. As the signed-in super
// admin, the database records the invitation (it checks the permission, refuses
// super admin and people already on the team, and keeps only a hash of the
// one-time code); this function then emails the code with the buyer's own
// email provider (see _shared/email.ts). The person joins on the app's
// "Join the team" page by signing in with that email and entering the code
// (accept_admin_invitation). Super admins are added in the SQL Editor only.
//
// Demo mode (no email key set): nothing is sent and the reply carries the code,
// so the console can show it for sharing by hand. With email, the code is never
// returned: only the invited inbox receives it.
import { HttpError, fromDbError, json, readJson, requireString, requireUuid, serve } from '../_shared/http.ts';
import { requireUser } from '../_shared/supabase.ts';
import { checkEmailSetup, emailProvider, sendEmail } from '../_shared/email.ts';
import { inviteEmail } from './email.ts';

interface Invitation {
  invitation_id: string;
  email: string;
  role: string;
  role_label: string;
  invite_code: string;
  expires_at: string;
  invited_by_name: string;
}

serve(async (req) => {
  if (req.method !== 'POST') throw new HttpError(405, 'METHOD_NOT_ALLOWED', 'Use POST.');
  const { client } = await requireUser(req);
  const body = await readJson(req);
  if (body.action === 'check') {
    const { data: who } = await client.rpc('admin_whoami');
    if ((who as { role?: string } | null)?.role !== 'super_admin') {
      throw new HttpError(403, 'NOT_ALLOWED', 'Only a super admin can check the email setup.');
    }
    const setup = await checkEmailSetup();
    return json({ status: setup.ready ? 'ready' : 'not_ready', provider: setup.provider, message: setup.message });
  }
  const resend = body.action === 'resend';
  const delivery = emailProvider() === 'demo' ? 'demo' : 'email';

  // As the signed-in super admin: permission, checks and the record.
  const { data, error } = resend
    ? await client.rpc('admin_resend_invitation', { p_invitation_id: requireUuid(body.invitation_id, 'invitation_id'), p_delivery: delivery })
    : await client.rpc('admin_invite_member', {
      p_email: requireString(body.email, 'Email', 254),
      p_role: requireString(body.role, 'Role', 40),
      p_delivery: delivery,
    });
  if (error) throw fromDbError(error);
  const inv = data as Invitation;
  const reply = {
    status: 'sent',
    delivery,
    invitation_id: inv.invitation_id,
    email: inv.email,
    role: inv.role,
    role_label: inv.role_label,
    expires_at: inv.expires_at,
  };
  if (delivery === 'demo') return json({ ...reply, invite_code: inv.invite_code });

  const message = inviteEmail({
    email: inv.email,
    role: inv.role,
    roleLabel: inv.role_label,
    code: inv.invite_code,
    invitedBy: inv.invited_by_name,
    expiresAt: inv.expires_at,
    appUrl: Deno.env.get('APP_URL') ?? '',
  });
  try {
    await sendEmail({ to: inv.email, ...message });
  } catch (e) {
    const why = String((e as Error)?.message ?? e).slice(0, 300);
    // Nobody received this code: a new invitation is withdrawn at once; a
    // re-sent one stays open so it can be sent again.
    if (!resend) await client.rpc('admin_revoke_invitation', { p_invitation_id: inv.invitation_id });
    throw new HttpError(502, 'EMAIL_FAILED', `The invitation email could not be sent. ${why}`);
  }
  return json(reply);
});
