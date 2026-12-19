-- DK Trading Journal subscription access gate
-- APPLY ONLY AFTER the subscription checkout + webhook flow has been tested in Razorpay Test Mode.
-- This migration preserves all existing permissive student policies and adds RESTRICTIVE
-- policies that require subscription entitlement when the enforcement flag is enabled.
-- The enforcement flag defaults OFF so applying this file alone does not lock out students.
--
-- Run after:
--   1) supabase-trading-journal.sql
--   2) supabase-journal-stage3-monitoring.sql
--   3) supabase-journal-stage6-12-upgrade.sql
--   4) supabase-journal-subscriptions-migration.sql

create table if not exists public.journal_subscription_access_config (
  singleton boolean primary key default true check (singleton),
  enforcement_enabled boolean not null default false,
  updated_at timestamptz not null default now()
);

insert into public.journal_subscription_access_config(singleton, enforcement_enabled)
values (true, false)
on conflict (singleton) do nothing;

alter table public.journal_subscription_access_config enable row level security;
revoke all on public.journal_subscription_access_config from anon, authenticated;
grant all on public.journal_subscription_access_config to service_role;

create or replace function public.journal_user_has_access()
returns boolean
language plpgsql
stable
security definer
set search_path = public, auth
as $$
declare
  v_user_id uuid := auth.uid();
  v_enforced boolean := false;
begin
  if v_user_id is null then
    return false;
  end if;

  select coalesce(c.enforcement_enabled, false)
    into v_enforced
    from public.journal_subscription_access_config c
    where c.singleton = true;

  -- Safe rollout: existing access remains unchanged until an admin deliberately enables enforcement.
  if not v_enforced then
    return true;
  end if;

  return exists (
    select 1
    from public.journal_subscriptions s
    where s.user_id = v_user_id
      and (
        (s.status = 'trialing' and s.trial_end is not null and s.trial_end > now())
        or
        (s.status = 'active' and s.current_period_end is not null and s.current_period_end > now())
      )
  );
end;
$$;

revoke all on function public.journal_user_has_access() from public, anon;
grant execute on function public.journal_user_has_access() to authenticated;

-- Restrictive policies are ANDed with existing permissive owner policies.
-- They do not replace or broaden the existing per-user ownership rules.
drop policy if exists "Journal subscription entitlement gate - trades" on public.trading_journal_trades;
create policy "Journal subscription entitlement gate - trades"
  on public.trading_journal_trades as restrictive
  for all to authenticated
  using (public.journal_user_has_access())
  with check (public.journal_user_has_access());

drop policy if exists "Journal subscription entitlement gate - capital" on public.trading_journal_capital_transactions;
create policy "Journal subscription entitlement gate - capital"
  on public.trading_journal_capital_transactions as restrictive
  for all to authenticated
  using (public.journal_user_has_access())
  with check (public.journal_user_has_access());

drop policy if exists "Journal subscription entitlement gate - risk" on public.trading_journal_risk_settings;
create policy "Journal subscription entitlement gate - risk"
  on public.trading_journal_risk_settings as restrictive
  for all to authenticated
  using (public.journal_user_has_access())
  with check (public.journal_user_has_access());

comment on function public.journal_user_has_access() is
  'Returns true while enforcement is disabled; after cutover, allows only a verified, unexpired trial or paid subscription.';
