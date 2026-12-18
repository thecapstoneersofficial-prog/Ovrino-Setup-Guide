// Shared HTTP helpers for every Ovrino Edge Function: CORS, JSON responses,
// input validation and mapping of database business errors (OVRINO_<CODE>).

export const corsHeaders: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, GET, OPTIONS',
};

export class HttpError extends Error {
  status: number;
  code: string;
  constructor(status: number, code: string, message: string) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json; charset=utf-8' },
  });
}

const STATUS_BY_CODE: Record<string, number> = {
  AUTH_REQUIRED: 401,
  NOT_ALLOWED: 403, RENTER_ONLY: 403, OWNER_ONLY: 403, VERIFICATION_REQUIRED: 403,
  ACCOUNT_INACTIVE: 403, OWN_LISTING: 403, ADMIN_ACCOUNT: 403,
  NOT_FOUND: 404,
  NOT_AVAILABLE: 409, INVALID_TRANSITION: 409, ALREADY_REVIEWED: 409, ALREADY_PENDING: 409,
  BLOCK_CONFLICTS_BOOKINGS: 409, TOO_MANY_HOLDS: 409, INVALID_STATE: 409, ACTIVE_BOOKINGS: 409,
  LISTING_UNAVAILABLE: 409, USE_EDGE_FUNCTION: 409,
};

// Database business errors arrive as { message: 'OVRINO_<CODE>', details: '<human text>' }.
export function fromDbError(error: { message?: string; details?: string } | null | undefined): HttpError {
  const message = error?.message ?? 'Database error';
  if (message.startsWith('OVRINO_')) {
    const code = message.slice('OVRINO_'.length);
    return new HttpError(STATUS_BY_CODE[code] ?? 400, code, error?.details || 'That action is not available.');
  }
  return new HttpError(400, 'DB_ERROR', message);
}

export async function readJson<T = Record<string, unknown>>(req: Request): Promise<T> {
  try {
    return (await req.json()) as T;
  } catch {
    throw new HttpError(400, 'INVALID_INPUT', 'Send a JSON body.');
  }
}

export const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function requireString(value: unknown, name: string, max = 500): string {
  if (typeof value !== 'string' || value.trim() === '' || value.length > max) {
    throw new HttpError(400, 'INVALID_INPUT', `${name} is required (max ${max} characters).`);
  }
  return value.trim();
}

export function optionalString(value: unknown, max = 2000): string | null {
  return typeof value === 'string' ? value.slice(0, max) : null;
}

export function requireUuid(value: unknown, name: string): string {
  const v = requireString(value, name, 36);
  if (!UUID_RE.test(v)) throw new HttpError(400, 'INVALID_INPUT', `${name} must be a UUID.`);
  return v;
}

// Error body: { error: { code, message } } plus the database's own shape at the
// top level ({ code, message: 'OVRINO_<CODE>', details: '<human text>' }), so
// the app reads `details` the same way for Edge Functions and Postgres functions.
function errorBody(code: string, text: string): Record<string, unknown> {
  return { error: { code, message: text }, code, message: `OVRINO_${code}`, details: text };
}

// Wraps a handler with CORS preflight support and uniform error responses.
export function serve(handler: (req: Request) => Promise<Response>): void {
  Deno.serve(async (req: Request) => {
    if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
    try {
      return await handler(req);
    } catch (e) {
      if (e instanceof HttpError) return json(errorBody(e.code, e.message), e.status);
      console.error(e);
      return json(errorBody('SERVER_ERROR', 'Something went wrong. Please try again.'), 500);
    }
  });
}
