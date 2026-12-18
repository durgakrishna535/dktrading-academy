-- DK Trading Academy: private Trading Journal
-- Run this script once in Supabase SQL Editor.
create table if not exists public.trading_journal_trades (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  trade_date timestamptz not null default now(),
  market text not null default 'Other',
  symbol text not null,
  side text not null check (side in ('BUY','SELL')),
  entry_price numeric(24,10) not null check (entry_price >= 0),
  exit_price numeric(24,10) not null check (exit_price >= 0),
  quantity numeric(24,10) not null check (quantity > 0),
  fees numeric(20,4) not null default 0 check (fees >= 0),
  stop_loss numeric(24,10),
  target numeric(24,10),
  strategy text,
  emotion text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists trading_journal_trades_user_date_idx
  on public.trading_journal_trades (user_id, trade_date desc);
alter table public.trading_journal_trades enable row level security;
drop policy if exists "Users can view their own journal trades" on public.trading_journal_trades;
create policy "Users can view their own journal trades"
  on public.trading_journal_trades for select to authenticated
  using (auth.uid() = user_id);
drop policy if exists "Users can insert their own journal trades" on public.trading_journal_trades;
create policy "Users can insert their own journal trades"
  on public.trading_journal_trades for insert to authenticated
  with check (auth.uid() = user_id);
drop policy if exists "Users can update their own journal trades" on public.trading_journal_trades;
create policy "Users can update their own journal trades"
  on public.trading_journal_trades for update to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);
drop policy if exists "Users can delete their own journal trades" on public.trading_journal_trades;
create policy "Users can delete their own journal trades"
  on public.trading_journal_trades for delete to authenticated
  using (auth.uid() = user_id);
