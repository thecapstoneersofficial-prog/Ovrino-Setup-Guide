// GET /functions/v1/payments-return?status=success|cancel&tx=<id>   (public)
// Where payment providers send the renter after checkout. Redirects into the
// app when APP_DEEP_LINK is set (for example ovrino://payment-return).
// Payment truth never comes from this page: the app asks payments-status, and
// webhooks confirm payments server-side.
Deno.serve((req: Request) => {
  const url = new URL(req.url);
  const status = url.searchParams.get('status') === 'success' ? 'success' : 'cancel';
  const tx = (url.searchParams.get('tx') ?? '').replace(/[^0-9a-f-]/gi, '').slice(0, 36);
  const deepLink = Deno.env.get('APP_DEEP_LINK');
  if (deepLink) {
    return Response.redirect(`${deepLink}?status=${status}&tx=${tx}`, 302);
  }
  const message = status === 'success'
    ? 'Payment received. You can return to the Ovrino app now.'
    : 'Payment canceled. No money was taken. You can return to the Ovrino app.';
  return new Response(message, { headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
});
