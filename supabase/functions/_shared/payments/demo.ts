// DEMO payment adapter: simulated payments that need no credentials.
// The whole checkout (stock hold + simulated payment + booking request) runs in
// one database transaction (public.start_checkout). Rows are flagged
// is_simulated and the database refuses them once payment_mode is 'live'.
import type { SupabaseClient } from 'jsr:@supabase/supabase-js@2';
import { fromDbError } from '../http.ts';

export interface CheckoutRequest {
  listing_id: string;
  start_at: string;
  end_at: string;
  quantity: number;
  fulfillment: string;
  notes: string;
  method: string;
  idempotency_key: string;
}

export async function demoCheckout(client: SupabaseClient, input: CheckoutRequest): Promise<Record<string, unknown>> {
  const { data, error } = await client.rpc('start_checkout', {
    p_listing_id: input.listing_id,
    p_start_at: input.start_at,
    p_end_at: input.end_at,
    p_quantity: input.quantity,
    p_fulfillment: input.fulfillment,
    p_notes: input.notes,
    p_method: input.method,
    p_idempotency_key: input.idempotency_key,
  });
  if (error) throw fromDbError(error);
  return { ...(data as Record<string, unknown>), checkout_url: null, mode: 'demo' };
}
