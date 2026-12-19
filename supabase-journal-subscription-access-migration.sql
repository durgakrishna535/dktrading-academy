-- DK Trading Journal subscription access status foundation.
-- Safe rollout: enforcement is OFF by default. Existing journal access is unchanged.
-- This RPC reports entitlement; it does not replace RLS checks on trade/capital tables.
-- Before enabling enforcement, update each existing journal table's RLS policies
-- to require this entitlement (while preserving owner/admin rules), then test thoroughly.

create table if not exists public.journal_subscription_access_config (
  config_key text primary key default 'journal' check (config_key = 'journal'),
  enforcement_enabled boolean not null default false,
  updated_at timestamptz not null default now()
);

insert into public.journal_subscription_access_config(config_key, enforcement_enabled)
values ('journal', false)
on conflict (config_key) do nothing;

alter table public.journal_subscription_access_config enable row level security;
revoke all on public.journal_subscription_access_config from anon, authenticated;

create or replace function public.get_journal_subscription_access()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, auth
as $$
declare
  v_user uuid := auth.uid();
  v_enforced boolean := false;
  v_admin boolean := false;
  v_sub_status text := null;
  v_trial_end timestamptz := null;
  v_current_period_end timestamptz := null;
  v_cancel_at_period_end boolean := false;
  v_allowed boolean := true;
begin
  if v_user is null then
    return jsonb_build_object('authenticated', false, 'enforcement_enabled', false, 'has_access', false, 'status', 'unauthenticated');
  end if;

  select coalesce(c.enforcement_enabled, false) into v_enforced
  from public.journal_subscription_access_config c
  where c.config_key = 'journal';
  v_enforced := coalesce(v_enforced, false);

  select exists(select 1 from public.academy_admins a where a.user_id = v_user) into v_admin;

  select s.status, s.trial_end, s.current_period_end, s.cancel_at_period_end
    into v_sub_status, v_trial_end, v_current_period_end, v_cancel_at_period_end
  from public.journal_subscriptions s
  where s.user_id = v_user
    and s.status in ('trialing','active','authenticated','past_due','halted','paused')
  order by s.created_at desc
  limit 1;

  if v_admin then
    v_allowed := true;
  elsif not v_enforced then
    v_allowed := true;
  else
    v_allowed := coalesce(
      (v_sub_status in ('trialing','authenticated') and v_trial_end is not null and v_trial_end > now())
      or (v_sub_status = 'active' and (v_current_period_end is null or v_current_period_end > now())),
      false
    );
  end if;

  return jsonb_build_object(
    'authenticated', true,
    'enforcement_enabled', v_enforced,
    'is_admin', v_admin,
    'has_access', v_allowed,
    'status', coalesce(v_sub_status, case when v_admin then 'admin' when not v_enforced then 'grandfathered' else 'no_subscription' end),
    'trial_end', v_trial_end,
    'current_period_end', v_current_period_end,
    'cancel_at_period_end', coalesce(v_cancel_at_period_end, false)
  );
end;
$$;

revoke all on function public.get_journal_subscription_access() from public, anon;
grant execute on function public.get_journal_subscription_access() to authenticated;


-- Enforce subscription entitlement at the database boundary while preserving existing
-- permissive owner/admin policies. Since enforcement_enabled defaults false, rollout
-- initially leaves all existing student access unchanged.
drop policy if exists "Journal subscription entitlement required" on public.trading_journal_trades;
create policy "Journal subscription entitlement required"
  on public.trading_journal_trades
  as restrictive
  for all
  to authenticated
  using (coalesce((public.get_journal_subscription_access() ->> 'has_access')::boolean, false))
  with check (coalesce((public.get_journal_subscription_access() ->> 'has_access')::boolean, false));

do $$
begin
  if to_regclass('public.trading_journal_capital_transactions') is not null then
    execute 'drop policy if exists "Journal subscription entitlement required" on public.trading_journal_capital_transactions';
    execute 'create policy "Journal subscription entitlement required" on public.trading_journal_capital_transactions as restrictive for all to authenticated using (coalesce((public.get_journal_subscription_access() ->> ''has_access'')::boolean, false)) with check (coalesce((public.get_journal_subscription_access() ->> ''has_access'')::boolean, false))';
  end if;
  if to_regclass('public.trading_journal_risk_settings') is not null then
    execute 'drop policy if exists "Journal subscription entitlement required" on public.trading_journal_risk_settings';
    execute 'create policy "Journal subscription entitlement required" on public.trading_journal_risk_settings as restrictive for all to authenticated using (coalesce((public.get_journal_subscription_access() ->> ''has_access'')::boolean, false)) with check (coalesce((public.get_journal_subscription_access() ->> ''has_access'')::boolean, false))';
  end if;
end $$;

comment on function public.get_journal_subscription_access() is
  'Returns current journal subscription entitlement. Advisory until matching RLS policies are updated; enforcement config defaults OFF.';


-- Admin-only subscription overview. No individual trade records or notes are returned.
create or replace function public.get_dk_journal_subscription_admin_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, auth
as $$
declare
  v_result jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.academy_admins a where a.user_id = auth.uid()
  ) then
    raise exception 'Not authorized' using errcode = '42501';
  end if;

  select jsonb_build_object(
    'counts', jsonb_build_object(
      'trialing', count(*) filter (where s.status in ('trialing','authenticated') and s.trial_end > now()),
      'active', count(*) filter (where s.status = 'active'),
      'past_due', count(*) filter (where s.status in ('past_due','halted')),
      'cancelled', count(*) filter (where s.status in ('cancelled','completed','expired')),
      'total', count(*)
    ),
    'subscriptions', coalesce(jsonb_agg(
      jsonb_build_object(
        'email', u.email,
        'plan', p.plan_name,
        'amount_paise', p.amount_paise,
        'status', s.status,
        'trial_end', s.trial_end,
        'period_end', s.current_period_end,
        'created_at', s.created_at
      ) order by s.created_at desc
    ), '[]'::jsonb)
  )
  into v_result
  from public.journal_subscriptions s
  join public.journal_subscription_plans p on p.id = s.plan_id
  left join auth.users u on u.id = s.user_id;

  return coalesce(v_result, jsonb_build_object('counts', '{}'::jsonb, 'subscriptions', '[]'::jsonb));
end;
$$;

revoke all on function public.get_dk_journal_subscription_admin_overview() from public, anon;
grant execute on function public.get_dk_journal_subscription_admin_overview() to authenticated;

