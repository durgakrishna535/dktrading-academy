# DK Trading Journal subscriptions — implementation notes

This is a staged, **not-yet-live** subscription implementation. It does not change the existing Academy checkout, student login, trade records, journal RLS, or Netlify site.

## Files
- `supabase-journal-subscriptions-migration.sql`: subscription schema and sample plan rows.
- `supabase/functions/journal-create-subscription/index.ts`: authenticated server-side subscription creation.
- `supabase/functions/journal-razorpay-webhook/index.ts`: signature-verified, idempotent webhook processor.

## Trial and billing model
The server reads the selected plan from Supabase; the browser cannot set price, trial length, or Razorpay plan ID. It creates a Razorpay subscription with `start_at = now + 7 days`. The student must authorize the recurring mandate in Razorpay Checkout. Access should be granted only after a verified `subscription.authenticated` event changes the row to `trialing`. The first recurring charge is scheduled at the configured start time. Never promise a trial is active merely because the subscription creation API returned an ID.

## Before deployment
1. Confirm final plan prices and create matching Razorpay recurring plans. The SQL currently contains sample prices ₹299 / ₹799 / ₹2,499 only.
2. Check the Razorpay account's Subscriptions feature and supported mandate methods.
3. Apply the SQL migration in Supabase after reviewing it.
4. Set Edge Function secrets: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, `RAZORPAY_WEBHOOK_SECRET`, and `JOURNAL_ALLOWED_ORIGIN`.
5. Deploy both functions. Configure Razorpay webhook URL to `/functions/v1/journal-razorpay-webhook` and subscribe to at least: `subscription.authenticated`, `subscription.activated`, `subscription.charged`, `subscription.pending`, `subscription.halted`, `subscription.paused`, `subscription.resumed`, `subscription.cancelled`, `subscription.completed`, and `payment.failed`.
6. Test with Razorpay test mode before enabling live mode.

## Important implementation gate
The current function is a backend foundation, not a complete production release. Before using it, review the Razorpay API payload and event semantics against the account's enabled subscription product, test webhook event payloads, and implement a safe checkout UI that invokes `journal-create-subscription` and opens Razorpay Checkout using the returned `subscription_id`. Do not grant journal access based on client-side callbacks. Add an entitlement check to every journal data operation (prefer a database RPC / server-controlled entitlement check) before restricting access; preserve trade data when access expires.

The webhook stores the event before changing subscription state. Duplicate event IDs are ignored. Unknown events are acknowledged without state changes. Server-role credentials must never be included in frontend code or GitHub secrets files.

## Current state
No SQL has been run, no Edge Function has been deployed, no Razorpay dashboard settings have been changed, and no Netlify deployment has been triggered.
