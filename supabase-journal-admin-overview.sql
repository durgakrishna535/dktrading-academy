-- DK Trading Journal Stage 2: secure admin-only student overview.
-- Run once in Supabase SQL Editor. Does not alter trade rows, login, or existing RLS policies.
-- The function returns summary metrics only; it never returns individual trade records or notes.

create or replace function public.get_dk_journal_admin_overview()
returns table (
  student_name text,
  student_email text,
  total_trades bigint,
  winning_trades bigint,
  net_pnl numeric,
  last_trade_date date
)
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if auth.uid() is null or not exists (
    select 1
    from public.academy_admins a
    where a.user_id = auth.uid()
  ) then
    raise exception 'Admin access denied'
      using errcode = '42501';
  end if;

  return query
  with trade_rows as (
    select
      t.user_id,
      t.trade_date,
      ((t.exit_price - t.entry_price)
        * t.quantity
        * case when t.side = 'Short' then -1 else 1 end
        - coalesce(t.fees, 0)) as trade_pnl
    from public.trading_journal_trades t
  ),
  student_totals as (
    select
      r.user_id,
      count(*)::bigint as total_trades,
      count(*) filter (where r.trade_pnl > 0)::bigint as winning_trades,
      coalesce(sum(r.trade_pnl), 0)::numeric as net_pnl,
      max(r.trade_date) as last_trade_date
    from trade_rows r
    group by r.user_id
  )
  select
    coalesce(
      nullif(u.raw_user_meta_data ->> 'full_name', ''),
      nullif(u.raw_user_meta_data ->> 'name', ''),
      'Student'
    )::text as student_name,
    coalesce(u.email, '')::text as student_email,
    s.total_trades,
    s.winning_trades,
    s.net_pnl,
    s.last_trade_date
  from student_totals s
  join auth.users u on u.id = s.user_id
  order by s.net_pnl desc, s.total_trades desc;
end;
$$;

revoke all on function public.get_dk_journal_admin_overview() from public, anon;
grant execute on function public.get_dk_journal_admin_overview() to authenticated;
