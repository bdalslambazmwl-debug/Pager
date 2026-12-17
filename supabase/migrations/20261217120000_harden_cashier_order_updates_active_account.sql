-- Pager: require an active cashier account for every cashier RPC order update.
-- RLS does not protect SECURITY DEFINER functions, so enforce the same
-- branch/account check inside the mutation function itself.
-- This changes no existing orders or cashier-account rows.
-- Apply only after reviewed Staging preflight and explicit approval.

begin;

create or replace function public.update_cashier_order(
  p_order_id uuid,
  p_status text default null,
  p_invoice_number text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_restaurant_id uuid;
  v_branch_id uuid;
  v_current_status text;
  v_invoice_number text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;
  if p_order_id is null then
    raise exception 'Order is required';
  end if;
  if p_status is not null and p_status not in ('ready', 'collected') then
    raise exception 'Invalid cashier status';
  end if;

  if p_invoice_number is not null then
    v_invoice_number := nullif(btrim(p_invoice_number), '');
    if v_invoice_number is null then
      raise exception 'Invoice number cannot be empty';
    end if;
    if length(v_invoice_number) > 80 then
      raise exception 'Invoice number cannot exceed 80 characters';
    end if;
  end if;
  if p_status is null and v_invoice_number is null then
    raise exception 'No update supplied';
  end if;

  select o.restaurant_id, o.branch_id, o.status
    into v_restaurant_id, v_branch_id, v_current_status
  from public.orders o
  where o.id = p_order_id
  for update;

  if v_restaurant_id is null then
    raise exception 'Order not found';
  end if;

  -- SECURITY DEFINER bypasses table RLS; repeat the active-account
  -- and exact-branch authorization check inside this RPC.
  if not exists (
    select 1
    from public.staff s
    join public.cashier_accounts ca
      on ca.user_id = s.user_id
     and ca.restaurant_id = s.restaurant_id
     and ca.branch_id = s.branch_id
    where s.user_id = auth.uid()
      and s.restaurant_id = v_restaurant_id
      and s.role = 'cashier'
      and s.branch_id = v_branch_id
      and ca.is_active = true
  ) then
    raise exception 'Cashier account is inactive or not assigned to this order branch';
  end if;

  if p_status = 'ready' and v_current_status <> 'preparing' then
    raise exception 'Only preparing orders can be marked ready';
  end if;
  if p_status = 'collected' and v_current_status <> 'ready' then
    raise exception 'Only ready orders can be marked collected';
  end if;

  update public.orders
  set invoice_number = coalesce(v_invoice_number, invoice_number),
      status = coalesce(p_status, status),
      ready_at = case when p_status = 'ready' then now() else ready_at end
  where id = p_order_id;

  return jsonb_build_object(
    'order_id', p_order_id,
    'status', coalesce(p_status, v_current_status),
    'updated', true
  );
end;
$function$;

revoke all on function public.update_cashier_order(uuid, text, text)
  from public, anon;
grant execute on function public.update_cashier_order(uuid, text, text)
  to authenticated;

commit;
