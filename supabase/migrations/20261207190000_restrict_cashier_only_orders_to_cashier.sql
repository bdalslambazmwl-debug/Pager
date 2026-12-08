-- Restrict cashier-only POS order creation to staff with the cashier role.
-- Replaces the function explicitly; does not alter existing order rows.

create or replace function public.create_cashier_only_order(
  p_branch_id uuid,
  p_invoice_number text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_system_mode text;
  v_order_id uuid;
  v_token uuid;
  v_order_day date;
  v_number integer;
  v_invoice_number text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  v_invoice_number := nullif(btrim(p_invoice_number), '');
  if v_invoice_number is null then
    raise exception 'Invoice number is required';
  end if;
  if length(v_invoice_number) > 80 then
    raise exception 'Invoice number cannot exceed 80 characters';
  end if;

  if p_branch_id is null then
    raise exception 'Branch is required';
  end if;

  select b.restaurant_id, r.system_mode
    into v_restaurant_id, v_system_mode
  from public.branches b
  join public.restaurants r on r.id = b.restaurant_id
  where b.id = p_branch_id
  for update of b;

  if v_restaurant_id is null then
    raise exception 'Branch not found';
  end if;

  if v_system_mode <> 'cashier_only' then
    raise exception 'This restaurant is not configured for cashier-only orders';
  end if;

  if not exists (
    select 1
    from public.staff s
    where s.restaurant_id = v_restaurant_id
      and s.user_id = auth.uid()
      and s.role = 'cashier'
  ) then
    raise exception 'A cashier account for this restaurant is required';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 0));

  v_order_day := (now() at time zone 'Asia/Riyadh')::date;

  select coalesce(max(o.number), 0) + 1
    into v_number
  from public.orders o
  where o.branch_id = p_branch_id
    and o.order_day = v_order_day;

  insert into public.orders (
    restaurant_id,
    branch_id,
    number,
    order_day,
    invoice_number,
    status,
    total_amount
  )
  values (
    v_restaurant_id,
    p_branch_id,
    v_number,
    v_order_day,
    v_invoice_number,
    'preparing',
    0
  )
  returning id, token into v_order_id, v_token;

  return jsonb_build_object(
    'order_id', v_order_id,
    'number', v_number,
    'token', v_token,
    'invoice_number', v_invoice_number,
    'status', 'preparing'
  );
end;
$$;

revoke all on function public.create_cashier_only_order(uuid, text) from public;
grant execute on function public.create_cashier_only_order(uuid, text) to authenticated;
