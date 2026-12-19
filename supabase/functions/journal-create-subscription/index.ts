// Supabase Edge Function: journal-create-subscription
// Deploy only after the subscription migration is applied and Razorpay plans/secrets are configured.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": Deno.env.get("JOURNAL_ALLOWED_ORIGIN") ?? "https://dktradingacademy.netlify.app",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  try {
    const authHeader = req.headers.get("Authorization") ?? "";
    if (!authHeader.startsWith("Bearer ")) return json({ error: "Authentication required" }, 401);

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const keyId = Deno.env.get("RAZORPAY_KEY_ID");
    const keySecret = Deno.env.get("RAZORPAY_KEY_SECRET");
    if (!supabaseUrl || !anonKey || !serviceKey || !keyId || !keySecret) {
      return json({ error: "Subscription service is not configured" }, 503);
    }

    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authHeader } },
      auth: { persistSession: false },
    });
    const { data: userData, error: userError } = await userClient.auth.getUser();
    if (userError || !userData.user) return json({ error: "Invalid session" }, 401);
    const userId = userData.user.id;

    const body = await req.json().catch(() => ({}));
    const planCode = String(body.plan_code ?? "");
    if (!["monthly", "quarterly", "yearly"].includes(planCode)) {
      return json({ error: "Choose a valid subscription plan" }, 400);
    }

    const admin = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
    const { data: plan, error: planError } = await admin
      .from("journal_subscription_plans")
      .select("id, plan_code, plan_name, amount_paise, currency, billing_period, billing_interval, trial_days, razorpay_plan_id")
      .eq("plan_code", planCode).eq("is_active", true).maybeSingle();
    if (planError || !plan) return json({ error: "Selected plan is unavailable" }, 404);
    if (!plan.razorpay_plan_id) return json({ error: "This plan is not yet configured in Razorpay. Please try later." }, 503);

    const { data: existing } = await admin.from("journal_subscriptions")
      .select("id").eq("user_id", userId)
      .in("status", ["created", "authenticated", "trialing", "active", "past_due", "halted"])
      .limit(1);
    if (existing?.length) return json({ error: "An existing subscription is already active or awaiting completion. Contact support to change plans." }, 409);

    // Seven-day trial: recurring billing starts 7 days after subscription creation.
    const trialDays = Number(plan.trial_days);
    if (!Number.isInteger(trialDays) || trialDays !== 7) return json({ error: "The configured trial period must be seven days" }, 409);
    const startAt = Math.floor(Date.now() / 1000) + trialDays * 86400;
    // Bounded subscription duration: 120 monthly cycles, 40 quarterly cycles, or 10 yearly cycles.
    const totalCount = plan.billing_period === "monthly" ? (Number(plan.billing_interval) === 3 ? 40 : 120) : 10;
    const receipt = crypto.randomUUID();

    const razorpayResponse = await fetch("https://api.razorpay.com/v1/subscriptions", {
      method: "POST",
      headers: {
        "Authorization": "Basic " + btoa(keyId + ":" + keySecret),
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        plan_id: plan.razorpay_plan_id,
        total_count: totalCount,
        start_at: startAt,
        customer_notify: 1,
        notes: { journal_user_id: userId, journal_plan_code: planCode, journal_receipt: receipt },
      }),
    });
    const razorpay = await razorpayResponse.json();
    if (!razorpayResponse.ok || !razorpay.id) {
      console.error("Razorpay subscription create failed", razorpay?.error?.code ?? razorpayResponse.status);
      return json({ error: "Could not create the subscription. Please try again later." }, 502);
    }

    const { data: saved, error: saveError } = await admin.from("journal_subscriptions").insert({
      user_id: userId,
      plan_id: plan.id,
      razorpay_subscription_id: razorpay.id,
      status: "created",
      trial_start: new Date().toISOString(),
      trial_end: new Date(startAt * 1000).toISOString(),
    }).select("id").single();

    if (saveError) {
      // Best-effort cancellation prevents an untracked provider subscription.
      await fetch("https://api.razorpay.com/v1/subscriptions/" + encodeURIComponent(razorpay.id) + "/cancel", {
        method: "POST",
        headers: { "Authorization": "Basic " + btoa(keyId + ":" + keySecret), "Content-Type": "application/json" },
        body: JSON.stringify({ cancel_at_cycle_end: 0 }),
      }).catch(() => undefined);
      console.error("Could not persist subscription", saveError.code);
      return json({ error: "Subscription could not be saved. Please contact support." }, 500);
    }

    return json({
      subscription_id: razorpay.id,
      razorpay_key_id: keyId,
      internal_subscription_id: saved.id,
      trial_days: trialDays,
      billing_starts_at: new Date(startAt * 1000).toISOString(),
      plan_name: plan.plan_name,
      amount_paise: plan.amount_paise,
      currency: plan.currency,
    });
  } catch (error) {
    console.error("journal-create-subscription error", error instanceof Error ? error.message : "unknown");
    return json({ error: "Unexpected subscription error" }, 500);
  }
});
