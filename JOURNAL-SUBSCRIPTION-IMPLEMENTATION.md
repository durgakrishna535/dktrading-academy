# DK Trading Journal subscriptions — staged implementation

This is a **prepared but not live** subscription implementation. Existing Academy checkout and login are unchanged. Journal subscription access enforcement defaults OFF, so existing users retain their current access until a deliberate, tested rollout.

## Files
- `supabase-journal-subscriptions-migration.sql`: subscription schema and sample plan rows.
- `supabase-journal-subscription-access-migration.sql`: entitlement RPC, restrictive RLS policies for trades/capital/risk tables, and an admin-only subscription summary RPC; enforcement defaults OFF.
- `supabase/functions/journal-create-subscription/index.ts`: authenticated server-side Razorpay subscription creation.
- `supabase/functions/journal-razorpay-webhook/index.ts`: webhook signature verification and event processing.
- `trading-journal.html`: subscription status and checkout UI, plus a collapsible admin Subscription Management panel (counts and plan/status/expiry metadata only).
- `JOURNAL-SUBSCRIPTION-IMPLEMENTATION.md`: this runbook.

## Trial and billing
The server reads price, interval, trial length and Razorpay plan ID from Supabase, not from the browser. It schedules Razorpay billing with `start_at = now + 7 days`; the student must authorize the recurring mandate in Razorpay Checkout. The UI callback does not grant access. Only a verified webhook can change subscription state.

Quarterly is represented as a monthly Razorpay plan with interval 3. The approved plan prices are ₹399 monthly, ₹999 quarterly and ₹3,999 yearly. They must be matched to actual Razorpay plan IDs before use.

## Before deployment
1. Create matching Razorpay recurring plans using the approved prices: ₹399 monthly, ₹999 quarterly (every 3 months), ₹3,999 yearly.
2. Check that Razorpay Subscriptions and the intended recurring mandate methods are enabled on the account.
3. The migration explicitly updates the three plan amounts to the approved ₹399 / ₹999 / ₹3,999 values, including existing seeded rows. Review and apply `supabase-journal-subscriptions-migration.sql` in Supabase.
4. Review and apply `supabase-journal-subscription-access-migration.sql`. The enforcement toggle remains OFF by default.
5. Set Edge Function secrets: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, `RAZORPAY_WEBHOOK_SECRET`, and `JOURNAL_ALLOWED_ORIGIN`.
6. Deploy both Edge Functions. Configure the Razorpay webhook URL as `/functions/v1/journal-razorpay-webhook` and subscribe to: `subscription.authenticated`, `subscription.activated`, `subscription.charged`, `subscription.pending`, `subscription.halted`, `subscription.paused`, `subscription.resumed`, `subscription.cancelled`, `subscription.completed`, and `payment.failed`.
7. Test using Razorpay test mode: authorization, trial, first charge, renewal, failure, pause, cancellation, webhook retries and duplicate delivery.
8. Verify the admin Subscription Management panel with an authorized `academy_admins` account. Only after all checks pass, deliberately enable enforcement in the config table. Never enable it before a verified trial and paid subscription have been tested.

## Security and rollout notes
- Subscription/payment writes are server-side only. Never expose the service-role key or Razorpay Key Secret in browser code.
- Students can read only their own subscription and payment-event rows.
- The access RPC returns entitlement. Restrictive RLS policies are added for journal trade/capital/risk tables while preserving existing permissive owner/admin policies. With the config OFF, access is unchanged.
- Preserve trade data when subscriptions expire; restrict access, do not delete data.
- Webhook event semantics and Razorpay API payloads must be validated against the account's enabled product in test mode before production use.
- Do not treat the current code as production-ready: verify the subscription create API response and webhook payloads end-to-end, review retry/idempotency behavior, test SQL against the live schema, and test the checkout UI on mobile and desktop.

## Review findings and safeguards
- The plan seed is non-destructive on reruns; it does not reset an administrator's configured price or Razorpay plan ID.
- The entitlement RPC treats a verified `authenticated` mandate with a future seven-day trial end as trial access. The enforcement flag remains OFF by default.
- The admin summary RPC checks membership in `academy_admins` server-side and returns subscription metadata only; it does not expose trades or journal notes.
- The subscription panel labels approved prices as pending confirmation. Do not activate checkout until the final plan prices and matching Razorpay plan IDs have been confirmed.

## Current state
GitHub source files and UI foundation are committed. **No Supabase SQL has been executed, no Edge Function has been deployed, no Razorpay dashboard settings or secrets have been changed, no subscription has been created, no access enforcement has been enabled, and no Netlify deployment has been triggered.**
