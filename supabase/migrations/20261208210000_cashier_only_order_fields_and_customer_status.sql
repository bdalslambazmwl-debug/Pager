-- Pager: ensure cashier-only order fields are present and backfill Riyadh order dates.
-- Additive and non-destructive: preserves existing orders and existing customer RPCs.

begin;

alter table public.orders
  add column if not exists order_day date,
  add column if not exists invoice_number text;

update public.orders
set order_day = (created_at at time zone 'Asia/Riyadh')::date
where order_day is null
  and created_at is not null;

alter table public.orders
  alter column order_day
  set default ((now() at time zone 'Asia/Riyadh')::date);

commit;
