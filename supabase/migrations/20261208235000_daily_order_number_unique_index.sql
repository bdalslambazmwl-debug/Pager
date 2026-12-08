-- Allow the same branch to reuse its daily order number on a different day.
-- Existing orders are preserved; the prior migration backfills order_day first.

begin;

drop index if exists public.orders_branch_number_key;

create unique index if not exists orders_branch_day_number_key
  on public.orders (branch_id, order_day, number);

commit;
