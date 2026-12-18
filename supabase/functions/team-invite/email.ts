// The admin team invitation email: Ovrino-branded HTML (tables and inline
// styles, so it renders in every mail app) plus a plain-text version.

export interface InviteDetails {
  email: string;
  role: string;
  roleLabel: string;
  code: string;
  invitedBy: string;
  expiresAt: string;
  /** The web app's address, e.g. https://app.yourdomain.com. Empty: no button. */
  appUrl?: string;
}

const ROLE_SUMMARY: Record<string, string> = {
  operations_admin: 'Day to day: people, approvals, listings, bookings, disputes and support.',
  finance_admin: 'Payments, refunds, host payouts and Ovrino earnings (view only).',
  support_agent: 'The support inbox and calls, bookings and disputes.',
  content_moderator: 'Listings, stores and reviews.',
};

export function roleSummary(role: string): string {
  return ROLE_SUMMARY[role] ?? 'The console sections of your role.';
}

export function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));
}

export function joinLink(appUrl: string | undefined, code: string): string {
  const base = (appUrl ?? '').trim().replace(/\/+$/, '');
  if (!/^https?:\/\//i.test(base)) return '';
  return `${base}/team/join?code=${encodeURIComponent(code)}`;
}

export function expiryText(iso: string): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return 'in 7 days';
  return d.toLocaleDateString('en-US', { month: 'long', day: 'numeric', year: 'numeric', timeZone: 'Asia/Manila' });
}

export function inviteEmail(i: InviteDetails): { subject: string; html: string; text: string } {
  const role = escapeHtml(i.roleLabel);
  const email = escapeHtml(i.email);
  const by = escapeHtml(i.invitedBy || 'The Ovrino team');
  const code = escapeHtml(i.code);
  const summary = escapeHtml(roleSummary(i.role));
  const expires = escapeHtml(expiryText(i.expiresAt));
  const link = joinLink(i.appUrl, i.code);
  const firstStep = link
    ? 'Tap <strong>Join the team</strong> above, or open Ovrino and go to <strong>Master Admin &rsaquo; Join the team</strong>.'
    : 'Open Ovrino and go to <strong>Master Admin &rsaquo; Join the team</strong>.';
  const button = link
    ? `<table role="presentation" cellpadding="0" cellspacing="0" style="margin:0 0 8px;"><tr><td style="border-radius:12px;background:#6A3BEA;">
         <a href="${escapeHtml(link)}" style="display:inline-block;padding:14px 28px;font-size:15px;font-weight:600;color:#FFFFFF;text-decoration:none;border-radius:12px;">Join the team</a>
       </td></tr></table>`
    : '';

  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>You're invited to the Ovrino team</title>
</head>
<body style="margin:0;padding:0;background:#F4F1FB;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;color:#1B1530;">
<div style="display:none;max-height:0;overflow:hidden;opacity:0;">Your code ${code}: join the Ovrino admin team as ${role}.</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#F4F1FB;">
  <tr><td align="center" style="padding:32px 12px;">
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;background:#FFFFFF;border-radius:20px;overflow:hidden;">
      <tr><td style="background:#5021C5;background-image:linear-gradient(135deg,#7C4DFF,#5021C5);padding:26px 32px;">
        <div style="font-size:24px;font-weight:800;letter-spacing:0.3px;color:#FFFFFF;">Ovrino</div>
        <div style="margin-top:4px;font-size:13px;color:#E6DEFF;">Master Admin team</div>
      </td></tr>
      <tr><td style="padding:32px 32px 8px;">
        <h1 style="margin:0 0 12px;font-size:22px;line-height:1.3;color:#1B1530;">You're invited to the Ovrino team</h1>
        <p style="margin:0 0 18px;font-size:15px;line-height:1.6;color:#4A4560;">${by} invited you to help run Ovrino as <strong style="color:#1B1530;">${role}</strong>.</p>
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 22px;background:#F6F2FF;border-radius:14px;">
          <tr><td style="padding:14px 16px;font-size:14px;line-height:1.55;color:#4A4560;">
            <strong style="color:#5021C5;">${role}</strong><br>${summary}
          </td></tr>
        </table>
        <p style="margin:0 0 8px;font-size:12px;font-weight:600;letter-spacing:1.2px;text-transform:uppercase;color:#6B6680;">Your invitation code</p>
        <div style="margin:0 0 22px;padding:16px;border:1px dashed #B9A6F5;border-radius:14px;background:#FBFAFF;text-align:center;font-family:'SFMono-Regular',Menlo,Consolas,'Courier New',monospace;font-size:30px;font-weight:700;letter-spacing:6px;color:#1B1530;">${code}</div>
        ${button}
        <h2 style="margin:24px 0 8px;font-size:15px;color:#1B1530;">How to join</h2>
        <ol style="margin:0 0 18px;padding-left:20px;font-size:14px;line-height:1.75;color:#4A4560;">
          <li>${firstStep}</li>
          <li>Sign in, or create your account, with <strong style="color:#1B1530;">${email}</strong>.</li>
          <li>Enter the code above.</li>
        </ol>
        <p style="margin:0 0 26px;font-size:13px;line-height:1.6;color:#6B6680;">The code works once, only for ${email}, until ${expires}.</p>
      </td></tr>
      <tr><td style="padding:18px 32px 26px;border-top:1px solid #EEEAF7;font-size:12px;line-height:1.6;color:#8A85A0;">
        If you were not expecting this invitation, you can ignore this email. Nothing changes until the code is used.
      </td></tr>
    </table>
  </td></tr>
</table>
</body>
</html>`;

  const text = [
    "You're invited to the Ovrino team",
    '',
    `${i.invitedBy || 'The Ovrino team'} invited you to help run Ovrino as ${i.roleLabel}.`,
    `${i.roleLabel}: ${roleSummary(i.role)}`,
    '',
    `Your invitation code: ${i.code}`,
    '',
    'How to join',
    link ? `1. Open ${link} (or open Ovrino and go to Master Admin > Join the team).` : '1. Open Ovrino and go to Master Admin > Join the team.',
    `2. Sign in, or create your account, with ${i.email}.`,
    '3. Enter the code above.',
    '',
    `The code works once, only for ${i.email}, until ${expiryText(i.expiresAt)}.`,
    'If you were not expecting this invitation, you can ignore this email.',
  ].join('\n');

  return { subject: `You're invited to join the Ovrino team as ${i.roleLabel}`, html, text };
}
