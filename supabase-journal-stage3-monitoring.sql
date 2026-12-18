-- DK Trading Journal Stage 3: monthly student performance, risk alerts and strategy summaries.
-- Run once in Supabase SQL Editor after deploying the Stage 3 journal page.
-- Student trades remain private under existing RLS. Admin receives aggregate summaries only.

create table if not exists public.trading_journal_risk_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  daily_loss_limit numeric(24,10) not null default 1000 check (daily_loss_limit >= 0),
  daily_profit_target numeric(24,10) not null default 1500 check (daily_profit_target >= 0),
  max_trades_per_day integer not null default 3 check (max_trades_per_day >= 1),
  updated_at timestamptz not null default now()
);

alter table public.trading_journal_risk_settings enable row level security;
drop policy if exists "Users can read own journal risk settings" on public.trading_journal_risk_settings;
create policy "Users can read own journal risk settings"
  on public.trading_journal_risk_settings for select to authenticated
  using (auth.uid() = user_id);
drop policy if exists "Users can insert own journal risk settings" on public.trading_journal_risk_settings;
create policy "Users can insert own journal risk settings"
  on public.trading_journal_risk_settings for insert to authenticated
  with check (auth.uid() = user_id);
drop policy if exists "Users can update own journal risk settings" on public.trading_journal_risk_settings;
create policy "Users can update own journal risk settings"
  on public.trading_journal_risk_settings for update to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
grant select, insert, update on public.trading_journal_risk_settings to authenticated;

create or replace function public.get_dk_journal_stage3_report(p_month date default date_trunc('month', current_date)::date)
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_start date := date_trunc('month', coalesce(p_month, current_date))::date;
  v_end date := (date_trunc('month', coalesce(p_month, current_date)) + interval '1 month')::date;
  v_result jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.academy_admins a where a.user_id = auth.uid()
  ) then
    raise exception 'Admin access denied' using errcode = '42501';
  end if;

  with trade_rows as (
    select
      t.user_id,
      t.trade_date,
      t.strategy_name,
      (
        (t.exit_price - t.entry_price)
        * case when t.market = 'Indian F&O'
          then coalesce(t.lots, 1)::numeric * coalesce(t.lot_size, 1)::numeric
          else t.quantity end
        * case when t.side = 'Short' then -1 else 1 end
        - coalesce(t.fees, 0)
      ) as trade_pnl
    from public.trading_journal_trades t
    where t.trade_date >= v_start and t.trade_date < v_end
  ),
  students as (
    select
      r.user_id,
      count(*)::bigint as total_trades,
      count(*) filter (where r.trade_pnl > 0)::bigint as winning_trades,
      coalesce(sum(r.trade_pnl), 0)::numeric as net_pnl,
      max(r.trade_date) as last_trade_date
    from trade_rows r
    group by r.user_id
  ),
  daily as (
    select r.user_id, r.trade_date, count(*)::bigint as trade_count,
      coalesce(sum(r.trade_pnl), 0)::numeric as daily_pnl
    from trade_rows r
    group by r.user_id, r.trade_date
  ),
  risk as (
    select d.*, coalesce(s.daily_loss_limit, 1000)::numeric as loss_limit,
      coalesce(s.daily_profit_target, 1500)::numeric as profit_target,
      coalesce(s.max_trades_per_day, 3)::integer as max_trades
    from daily d
    left join public.trading_journal_risk_settings s on s.user_id = d.user_id
  ),
  strategy as (
    select r.user_id, coalesce(nullif(trim(r.strategy_name), ''), 'Unassigned') as strategy_name,
      count(*)::bigint as total_trades,
      count(*) filter (where r.trade_pnl > 0)::bigint as winning_trades,
      coalesce(sum(r.trade_pnl), 0)::numeric as net_pnl
    from trade_rows r
    group by r.user_id, coalesce(nullif(trim(r.strategy_name), ''), 'Unassigned')
  )
  select jsonb_build_object(
    'month', to_char(v_start, 'YYYY-MM'),
    'students', coalesce((
      select jsonb_agg(jsonb_build_object(
        'student_name', coalesce(nullif(u.raw_user_meta_data ->> 'full_name',''), nullif(u.raw_user_meta_data ->> 'name',''), 'Student'),
        'student_email', coalesce(u.email,''),
        'total_trades', s.total_trades,
        'winning_trades', s.winning_trades,
        'win_rate', case when s.total_trades > 0 then round(s.winning_trades::numeric * 100 / s.total_trades, 1) else 0 end,
        'net_pnl', s.net_pnl,
        'last_trade_date', s.last_trade_date
      ) order by s.net_pnl desc, s.total_trades desc)
      from students s join auth.users u on u.id = s.user_id
    ), '[]'::jsonb),
    'risk_alerts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'student_name', coalesce(nullif(u.raw_user_meta_data ->> 'full_name',''), nullif(u.raw_user_meta_data ->> 'name',''), 'Student'),
        'trade_date', r.trade_date,
        'trade_count', r.trade_count,
        'daily_pnl', r.daily_pnl,
        'alerts', to_jsonb(array_remove(array[
          case when r.loss_limit > 0 and r.daily_pnl <= -r.loss_limit then 'Daily loss limit reached' end,
          case when r.profit_target > 0 and r.daily_pnl >= r.profit_target then 'Daily profit lock reached' end,
          case when r.trade_count >= r.max_trades then 'Maximum trades per day reached' end
        ], null))
      ) order by r.trade_date desc, u.email)
      from risk r join auth.users u on u.id = r.user_id
      where (r.loss_limit > 0 and r.daily_pnl <= -r.loss_limit)
         or (r.profit_target > 0 and r.daily_pnl >= r.profit_target)
         or r.trade_count >= r.max_trades
    ), '[]'::jsonb),
    'strategies', coalesce((
      select jsonb_agg(jsonb_build_object(
        'student_name', coalesce(nullif(u.raw_user_meta_data ->> 'full_name',''), nullif(u.raw_user_meta_data ->> 'name',''), 'Student'),
        'strategy_name', st.strategy_name,
        'total_trades', st.total_trades,
        'winning_trades', st.winning_trades,
        'win_rate', case when st.total_trades > 0 then round(st.winning_trades::numeric * 100 / st.total_trades, 1) else 0 end,
        'net_pnl', st.net_pnl
      ) order by u.email, st.net_pnl desc)
      from strategy st join auth.users u on u.id = st.user_id
    ), '[]'::jsonb)
  ) into v_result;

  return v_result;
end;
$$;

revoke all on function public.get_dk_journal_stage3_report(date) from public, anon;
grant execute on function public.get_dk_journal_stage3_report(date) to authenticated;
