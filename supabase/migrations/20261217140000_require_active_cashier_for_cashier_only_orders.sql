-- Pager: close the invoice-number-only bypass for cashier-only order inserts.
-- Any order inserted for a cashier-only restaurant must come from an active
-- cashier account assigned to the exact same branch. This also protects
-- against direct calls to older/public customer-order RPCs.
-- Existing orders are not modified.

begin;

create or replace function public.guard_customer_order_mode()
returns trigger
language plpgsql
security definer
set search_path = ''
as $guard_customer_order_mode$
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

  if v_system_mode = 'cashier_only' then
    if nullif(btrim(new.invoice_number), '') is null then
      raise exception 'Online customer orders are disabled for this restaurant';
    end if;

    if auth.uid() is null or not exists (
      select 1
      from public.staff s
      join public.cashier_accounts ca
        on ca.user_id = s.user_id
       and ca.restaurant_id = s.restaurant_id
       and ca.branch_id = s.branch_id
      where s.user_id = auth.uid()
        and s.restaurant_id = new.restaurant_id
        and s.branch_id = new.branch_id
        and s.role = 'cashier'
        and ca.is_active = true
    ) then
      raise exception 'An active cashier assigned to this branch is required';
    end if;
  end if;

  return new;
end;
$guard_customer_order_mode$;

revoke all on function public.guard_customer_order_mode()
  from public, anon, authenticated;

commit;
