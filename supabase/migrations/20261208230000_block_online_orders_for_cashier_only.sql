-- Prevent direct calls to online order RPCs from creating orders
-- for restaurants configured as cashier-only.
-- Cashier-only POS orders remain allowed because they require an invoice number.
-- Existing order rows are not changed.

begin;

create or replace function public.enforce_restaurant_order_mode()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if nullif(btrim(coalesce(new.invoice_number, '')), '') is null
     and exists (
       select 1
       from public.restaurants r
       where r.id = new.restaurant_id
         and r.system_mode = 'cashier_only'
     ) then
    raise exception 'Online ordering is disabled for this restaurant';
  end if;

  return new;
end;
$$;

drop trigger if exists enforce_restaurant_order_mode_on_insert
  on public.orders;

create trigger enforce_restaurant_order_mode_on_insert
before insert on public.orders
for each row
execute function public.enforce_restaurant_order_mode();

revoke all on function public.enforce_restaurant_order_mode() from public;

commit;
