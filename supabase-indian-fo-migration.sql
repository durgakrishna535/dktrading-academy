-- DK Trading Journal: Indian F&O contract fields migration.
-- Run once in Supabase SQL Editor. Safe for existing journal rows.
alter table public.trading_journal_trades
  add column if not exists instrument_type text,
  add column if not exists option_type text,
  add column if not exists strike_price numeric(24,10),
  add column if not exists expiry_date date,
  add column if not exists lot_size integer,
  add column if not exists lots integer;
