-- Pager: keep the Staging cashier-only order guard in source control.
-- The earlier 20261216170000 migration checked only the invoice number.
-- This follow-up also requires the authenticated user to be actively assigned
-- as a cashier to the exact branch receiving the order.
-- No existing orders, accounts, or assignments are modified.

begin;

create or replace function public.guard_customer_order_mode()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if not exists (
    select 1
    from public.restaurants r
    where r.id = new.restaurant_id
  ) then
    raise exception 'Restaurant not found';
  end if;

  if (
    select r.system_mode
    from public.restaurants r
    where r.id = new.restaurant_id
  ) = 'cashier_only' then
    if nullif(btrim(new.invoice_number), '') is null then
      raise exception 'Invoice number is required';
    end if;

    if auth.uid() is null then
      raise exception 'Authentication required';
    end if;

    if not exists (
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
      raise exception 'Active cashier assignment required for this branch';
    end if;
  end if;

  return new;
end;
$function$;

revoke all on function public.guard_customer_order_mode()
  from public, anon, authenticated;

commit;
