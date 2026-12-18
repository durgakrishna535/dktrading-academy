-- DK Trading Journal: Strategy Performance fields
-- Run once in Supabase SQL Editor after deploying the updated journal page.
alter table public.trading_journal_trades
  add column if not exists strategy_name text not null default '',
  add column if not exists stop_loss numeric(24,10),
  add column if not exists target_price numeric(24,10),
  add column if not exists entry_reason text not null default '',
  add column if not exists mistakes text not null default '';
