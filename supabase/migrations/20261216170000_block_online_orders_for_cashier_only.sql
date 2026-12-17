-- Pager: enforce cashier-only mode at the database boundary.
-- The public menu already hides online ordering for cashier_only restaurants.
-- This trigger also blocks direct calls to the legacy customer-order RPC.
-- Cashier POS orders remain allowed because their invoice number is mandatory.
-- No existing orders are modified.

begin;

create or replace function public.guard_customer_order_mode()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_system_mode text;
begin
  select r.system_mode
    into v_system_mode
  from public.restaurants r
  where r.id = new.restaurant_id;

  if v_system_mode is null then
    raise exception 'Restaurant not found';
  end if;

  if v_system_mode = 'cashier_only'
     and nullif(btrim(new.invoice_number), '') is null then
    raise exception 'Online customer orders are disabled for this restaurant';
  end if;

  return new;
end;
$$;

drop trigger if exists orders_guard_customer_order_mode on public.orders;

create trigger orders_guard_customer_order_mode
before insert on public.orders
for each row
execute function public.guard_customer_order_mode();

revoke all on function public.guard_customer_order_mode()
  from public, anon, authenticated;

commit;
