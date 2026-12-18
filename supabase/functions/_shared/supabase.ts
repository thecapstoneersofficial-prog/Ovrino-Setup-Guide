// Supabase clients and caller authentication for Ovrino Edge Functions.
// The service key is injected by Supabase into the functions runtime; it never
// leaves the server and is never needed by the app or by FlutterFlow.
import { createClient, type SupabaseClient, type User } from 'jsr:@supabase/supabase-js@2';
import { HttpError } from './http.ts';

export const SUPABASE_URL = Deno.env.get('SUPABASE_URL') ?? '';

function firstKey(jsonMap: string | undefined): string | undefined {
  if (!jsonMap) return undefined;
  try {
    const map = JSON.parse(jsonMap) as Record<string, string>;
    return map.default ?? Object.values(map)[0];
  } catch {
    return undefined;
  }
}

// Legacy key names first, then the new API-key variables.
export function serviceKeySource(): string {
  if (Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')) return 'SUPABASE_SERVICE_ROLE_KEY';
  if (firstKey(Deno.env.get('SUPABASE_SECRET_KEYS'))) return 'SUPABASE_SECRET_KEYS';
  return 'missing';
}

function serviceKey(): string {
  const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || firstKey(Deno.env.get('SUPABASE_SECRET_KEYS'));
  if (!key) throw new HttpError(500, 'SERVER_MISCONFIGURED', 'The service key is not available to this function.');
  return key;
}

function publicKey(): string {
  const key = Deno.env.get('SUPABASE_ANON_KEY') || firstKey(Deno.env.get('SUPABASE_PUBLISHABLE_KEYS'));
  if (!key) throw new HttpError(500, 'SERVER_MISCONFIGURED', 'The public key is not available to this function.');
  return key;
}

const noSession = { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } };
let admin: SupabaseClient | null = null;

// Bypasses RLS. Use only for server-side steps the caller has been authorized for.
export function adminClient(): SupabaseClient {
  if (!admin) admin = createClient(SUPABASE_URL, serviceKey(), noSession);
  return admin;
}

// Acts as the signed-in user: RLS and auth.uid() apply exactly as in the app.
export function userClient(jwt: string): SupabaseClient {
  return createClient(SUPABASE_URL, publicKey(), {
    ...noSession,
    global: { headers: { Authorization: `Bearer ${jwt}` } },
  });
}

export interface AuthContext {
  user: User;
  jwt: string;
  client: SupabaseClient;
}

// Verifies the caller's session with Supabase Auth. Works with both legacy and
// new JWT signing keys, which is why functions deploy with --no-verify-jwt.
export async function requireUser(req: Request): Promise<AuthContext> {
  const jwt = (req.headers.get('Authorization') ?? '').replace(/^Bearer\s+/i, '').trim();
  if (!jwt || jwt.startsWith('sb_')) throw new HttpError(401, 'AUTH_REQUIRED', 'Sign in first.');
  const { data, error } = await adminClient().auth.getUser(jwt);
  if (error || !data?.user) throw new HttpError(401, 'AUTH_REQUIRED', 'Your session has expired. Sign in again.');
  return { user: data.user, jwt, client: userClient(jwt) };
}

// Reads one non-secret platform setting (payment_mode, currency, …).
export async function getSetting<T = unknown>(key: string, fallback: T): Promise<T> {
  const { data } = await adminClient().from('platform_settings').select('value').eq('key', key).maybeSingle();
  return (data?.value ?? fallback) as T;
}
