// Supabase Edge Function: journal-razorpay-webhook
// Configure Razorpay webhook URL to this function and store its signing secret as RAZORPAY_WEBHOOK_SECRET.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

function hex(bytes: Uint8Array) {
  return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
}
async function hmacSha256(secret: string, message: string) {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message))));
}
function constantTimeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405 });
  try {
    const secret = Deno.env.get("RAZORPAY_WEBHOOK_SECRET");
    const url = Deno.env.get("SUPABASE_URL");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!secret || !url || !serviceKey) return new Response("Webhook not configured", { status: 503 });

    const rawBody = await req.text();
    const supplied = req.headers.get("X-Razorpay-Signature") ?? "";
    const expected = await hmacSha256(secret, rawBody);
    if (!constantTimeEqual(supplied, expected)) return new Response("Invalid signature", { status: 401 });

    const event = JSON.parse(rawBody);
    const eventId = String(req.headers.get("x-razorpay-event-id") ?? "");
    const eventType = String(event.event ?? "");
    if (!eventId || !eventType) return new Response("Missing event identity", { status: 400 });

    const admin = createClient(url, serviceKey, { auth: { persistSession: false } });
    const entity = event.payload?.subscription?.entity ?? {};
    const payment = event.payload?.payment?.entity ?? {};
    const razorpaySubscriptionId = String(entity.id ?? payment.subscription_id ?? "");
    if (!razorpaySubscriptionId) return new Response("No subscription reference", { status: 200 });

    const { data: sub, error: lookupError } = await admin.from("journal_subscriptions")
      .select("id, user_id, status").eq("razorpay_subscription_id", razorpaySubscriptionId).maybeSingle();
    if (lookupError) throw lookupError;
    if (!sub) return new Response("Subscription not found", { status: 200 });

    const amount = Number(payment.amount ?? 0);
    const paymentId = String(payment.id ?? "");
    const paymentStatus = String(payment.status ?? "");
    const { error: eventInsertError } = await admin.from("journal_payment_events").insert({
      provider_event_id: eventId,
      event_type: eventType,
      user_id: sub.user_id,
      subscription_id: sub.id,
      razorpay_subscription_id: razorpaySubscriptionId,
      razorpay_payment_id: paymentId || null,
      amount_paise: amount || null,
      currency: String(payment.currency ?? "INR"),
      payment_status: paymentStatus || null,
      processed_at: new Date().toISOString(),
    });
    if (eventInsertError?.code === "23505") return new Response("Duplicate event ignored", { status: 200 });
    if (eventInsertError) throw eventInsertError;

    const now = new Date().toISOString();
    const patch: Record<string, unknown> = { updated_at: now };
    switch (eventType) {
      case "subscription.authenticated":
        patch.status = "trialing";
        break;
      case "subscription.activated":
      case "subscription.charged":
        patch.status = "active";
        patch.last_payment_at = eventType === "subscription.charged" ? now : undefined;
        if (entity.current_start) patch.current_period_start = new Date(Number(entity.current_start) * 1000).toISOString();
        if (entity.current_end) patch.current_period_end = new Date(Number(entity.current_end) * 1000).toISOString();
        break;
      case "subscription.pending":
        patch.status = "authenticated";
        break;
      case "subscription.halted":
        patch.status = "halted";
        break;
      case "subscription.paused":
        patch.status = "paused";
        break;
      case "subscription.resumed":
        patch.status = "active";
        break;
      case "subscription.cancelled":
        patch.status = "cancelled";
        patch.cancelled_at = now;
        patch.ended_at = now;
        break;
      case "subscription.completed":
        patch.status = "completed";
        patch.ended_at = now;
        break;
      case "payment.failed":
        patch.status = "past_due";
        break;
      default:
        return new Response("Event accepted; no state change required", { status: 200 });
    }
    for (const key of Object.keys(patch)) if (patch[key] === undefined) delete patch[key];
    const { error: updateError } = await admin.from("journal_subscriptions").update(patch).eq("id", sub.id);
    if (updateError) {
      // Remove the event ledger row so Razorpay retries can safely process it again.
      await admin.from("journal_payment_events").delete().eq("provider_event_id", eventId);
      throw updateError;
    }
    return new Response("ok", { status: 200 });
  } catch (error) {
    console.error("journal-razorpay-webhook error", error instanceof Error ? error.message : "unknown");
    return new Response("Webhook processing failed", { status: 500 });
  }
});
