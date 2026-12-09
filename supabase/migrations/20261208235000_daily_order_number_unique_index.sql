-- Allow a branch to reuse its order number on a different Riyadh day.
-- Existing orders are preserved; the prior migration backfills order_day first.
-- Handle either a standalone index or a UNIQUE constraint with this legacy name.

begin;

do $$
begin
  if exists (
    select 1
    from pg_constraint
    where conrelid = 'public.orders'::regclass
      and conname = 'orders_branch_number_key'
  ) then
    alter table public.orders
      drop constraint orders_branch_number_key;
  else
    drop index if exists public.orders_branch_number_key;
  end if;
end;
$$;

create unique index if not exists orders_branch_day_number_key
  on public.orders (branch_id, order_day, number);

commit;
