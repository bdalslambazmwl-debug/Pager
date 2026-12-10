-- Role-based restaurant staff permissions and cashier-safe order updates.
-- Staged migration: review before applying to Supabase.

begin;

drop policy if exists branches_b_all on public.branches;
drop policy if exists b_all on public.branches;
drop policy if exists categories_restaurant_staff on public.menu_categories;
drop policy if exists items_restaurant_staff on public.menu_items;
drop policy if exists o_all on public.orders;

create policy branches_staff_read
on public.branches for select to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = branches.restaurant_id
));

create policy branches_owner_manager_manage
on public.branches for all to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = branches.restaurant_id
    and s.role in ('owner', 'manager')
))
with check (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = branches.restaurant_id
    and s.role in ('owner', 'manager')
));

create policy categories_staff_read
on public.menu_categories for select to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = menu_categories.restaurant_id
));

create policy categories_owner_manager_manage
on public.menu_categories for all to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = menu_categories.restaurant_id
    and s.role in ('owner', 'manager')
))
with check (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = menu_categories.restaurant_id
    and s.role in ('owner', 'manager')
));

create policy items_staff_read
on public.menu_items for select to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = menu_items.restaurant_id
));

create policy items_owner_manager_manage
on public.menu_items for all to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = menu_items.restaurant_id
    and s.role in ('owner', 'manager')
))
with check (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = menu_items.restaurant_id
    and s.role in ('owner', 'manager')
));

create policy orders_staff_read
on public.orders for select to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = orders.restaurant_id
));

create or replace function public.update_cashier_order(
  p_order_id uuid,
  p_status text default null,
  p_invoice_number text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_restaurant_id uuid;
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

  select o.restaurant_id, o.status
    into v_restaurant_id, v_current_status
  from public.orders o
  where o.id = p_order_id
  for update;

  if v_restaurant_id is null then
    raise exception 'Order not found';
  end if;
  if not exists (
    select 1 from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = v_restaurant_id
      and s.role = 'cashier'
  ) then
    raise exception 'Cashier access required';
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

revoke all on function public.update_cashier_order(uuid, text, text) from public;
grant execute on function public.update_cashier_order(uuid, text, text) to authenticated;

drop policy if exists restaurants_owner_manager_update on public.restaurants;
create policy restaurants_owner_manager_update
on public.restaurants for update to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = restaurants.id
    and s.role in ('owner', 'manager')
))
with check (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = restaurants.id
    and s.role in ('owner', 'manager')
));

commit;
