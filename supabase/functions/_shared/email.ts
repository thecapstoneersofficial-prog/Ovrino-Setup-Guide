// Transactional email for Ovrino Edge Functions (admin team invitations).
//
// The provider is picked by which secret is set (the buyer's own account):
//   BREVO_API_KEY   Brevo (create an API key under Brevo > SMTP & API > API keys;
//                   it is not the SMTP key that Supabase Auth uses)
//   RESEND_API_KEY  Resend
// plus EMAIL_FROM, a sender the provider has verified: "Ovrino <team@yourdomain.com>".
// With neither key set nothing is sent (demo mode): the caller shows the code instead.
// Email APIs over HTTPS are used because Edge Functions cannot rely on SMTP port 587.

export type EmailProvider = 'brevo' | 'resend' | 'demo';

export interface EmailMessage {
  to: string;
  subject: string;
  html: string;
  text: string;
}

/** Reads one secret; [all] lists every secret (to find a key saved under another name). */
export type Env = ((name: string) => string | undefined) & { all?: () => Record<string, string> };
const denoEnv: Env = Object.assign((name: string) => Deno.env.get(name), { all: () => Deno.env.toObject() });

const clean = (v: string) => v.trim().replace(/^["']|["']$/g, '').trim();

/**
 * The Brevo API key: BREVO_API_KEY, or any secret holding one (they start with
 * "xkeysib-") saved under another name in the dashboard.
 */
export function brevoKey(env: Env = denoEnv): string | undefined {
  const named = env('BREVO_API_KEY');
  if (named && clean(named)) return clean(named);
  for (const [name, value] of Object.entries(env.all?.() ?? {})) {
    if (!name.startsWith('SUPABASE_') && typeof value === 'string' && clean(value).startsWith('xkeysib-')) return clean(value);
  }
  return undefined;
}

/** The name of a secret holding a Brevo SMTP key (xsmtpsib-…), which the email API cannot use. */
export function brevoSmtpKeySecret(env: Env = denoEnv): string | undefined {
  for (const [name, value] of Object.entries(env.all?.() ?? {})) {
    if (typeof value === 'string' && clean(value).startsWith('xsmtpsib-')) return name;
  }
  return undefined;
}

export function emailProvider(env: Env = denoEnv): EmailProvider {
  if (brevoKey(env)) return 'brevo';
  if (env('RESEND_API_KEY')) return 'resend';
  return 'demo';
}

/** "Ovrino <team@x.com>", "\"Ovrino\" <team@x.com>" or "team@x.com" as a name and an address. */
export function parseSender(from: string): { name: string; email: string } {
  const m = from.match(/^\s*(.*?)\s*<\s*([^<>\s]+@[^<>\s]+\.[^<>\s]+)\s*>\s*$/);
  if (m) return { name: m[1].replace(/^"(.*)"$/, '$1').trim() || 'Ovrino', email: m[2] };
  const email = from.trim();
  if (!/^[^@\s<>]+@[^@\s<>]+\.[^@\s<>]+$/.test(email)) {
    throw new Error('EMAIL_FROM must be an email address, for example "Ovrino <team@yourdomain.com>".');
  }
  return { name: 'Ovrino', email };
}

function providerMessage(body: string): string {
  try {
    const j = JSON.parse(body);
    return String(j.message ?? j.error?.message ?? j.error ?? j.name ?? body).slice(0, 200);
  } catch {
    return body.slice(0, 200);
  }
}

/**
 * Checks the email setup without sending anything: the provider key (Brevo's
 * account endpoint, or Resend's domains) and the sender.
 */
export async function checkEmailSetup(
  env: Env = denoEnv,
  fetcher: typeof fetch = fetch,
): Promise<{ provider: EmailProvider; ready: boolean; message: string }> {
  const provider = emailProvider(env);
  if (provider === 'demo') {
    const smtp = brevoSmtpKeySecret(env);
    if (smtp) {
      return {
        provider,
        ready: false,
        message: `The secret ${smtp} holds a Brevo SMTP key (xsmtpsib-…). The email API needs an API key (xkeysib-…): Brevo > SMTP & API > API keys.`,
      };
    }
    return { provider, ready: false, message: 'Demo mode: no email key is set (BREVO_API_KEY or RESEND_API_KEY), so invitations show the code instead.' };
  }
  const name = provider === 'brevo' ? 'Brevo' : 'Resend';
  const from = env('EMAIL_FROM');
  if (!from) return { provider, ready: false, message: 'EMAIL_FROM is not set (a sender your email provider has verified).' };
  try {
    parseSender(from);
  } catch (e) {
    return { provider, ready: false, message: (e as Error).message };
  }
  const res = provider === 'brevo'
    ? await fetcher('https://api.brevo.com/v3/account', { headers: { 'api-key': brevoKey(env)!, accept: 'application/json' } })
    : await fetcher('https://api.resend.com/domains', { headers: { authorization: `Bearer ${env('RESEND_API_KEY')!}` } });
  const body = await res.text();
  // A Resend key limited to sending cannot list domains, but it can send.
  if (provider === 'resend' && !res.ok && /restricted/i.test(body)) {
    return { provider, ready: true, message: 'Resend accepted the key (a sending-only key).' };
  }
  if (!res.ok) return { provider, ready: false, message: `${name} refused the key (${res.status}): ${providerMessage(body)}` };
  return { provider, ready: true, message: `${name} accepted the key; invitations are emailed.` };
}

/** Sends [msg] with the configured provider. Demo mode sends nothing. */
export async function sendEmail(
  msg: EmailMessage,
  env: Env = denoEnv,
  fetcher: typeof fetch = fetch,
): Promise<{ provider: EmailProvider; id: string }> {
  const provider = emailProvider(env);
  if (provider === 'demo') return { provider, id: '' };
  const from = env('EMAIL_FROM');
  if (!from) throw new Error('EMAIL_FROM is not set (a sender your email provider has verified).');
  const sender = parseSender(from);
  const res = provider === 'brevo'
    ? await fetcher('https://api.brevo.com/v3/smtp/email', {
      method: 'POST',
      headers: { 'api-key': brevoKey(env)!, 'content-type': 'application/json', accept: 'application/json' },
      body: JSON.stringify({ sender, to: [{ email: msg.to }], subject: msg.subject, htmlContent: msg.html, textContent: msg.text }),
    })
    : await fetcher('https://api.resend.com/emails', {
      method: 'POST',
      headers: { authorization: `Bearer ${env('RESEND_API_KEY')!}`, 'content-type': 'application/json' },
      body: JSON.stringify({ from: `${sender.name} <${sender.email}>`, to: [msg.to], subject: msg.subject, html: msg.html, text: msg.text }),
    });
  const body = await res.text();
  if (!res.ok) throw new Error(`${provider === 'brevo' ? 'Brevo' : 'Resend'} refused the email (${res.status}): ${providerMessage(body)}`);
  let id = '';
  try {
    const j = JSON.parse(body);
    id = String(j.messageId ?? j.id ?? '');
  } catch {
    // A 2xx without JSON still means the provider accepted it.
  }
  return { provider, id };
}
