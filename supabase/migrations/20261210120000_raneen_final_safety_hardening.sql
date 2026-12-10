-- Raneen staging safety hardening.
-- Protect order/branch integrity and make cashier assignment changes atomic.
-- Existing order and cashier records are preserved.

begin;

-- Replace the branch-only cascading FK with a composite restrictive FK.
-- This guarantees an order's branch belongs to the same restaurant and
-- prevents deleting a branch while it still has orders.
alter table public.orders
  drop constraint if exists orders_branch_id_fkey;

alter table public.orders
  add constraint orders_branch_restaurant_fkey
  foreign key (branch_id, restaurant_id)
  references public.branches(id, restaurant_id)
  on delete restrict
  not valid;

alter table public.orders
  validate constraint orders_branch_restaurant_fkey;

-- Owners/managers may create and edit branches, but may not delete them.
-- Platform-admin policy remains separate; the FK above still protects orders.
drop policy if exists branches_owner_manager_manage on public.branches;
drop policy if exists branches_owner_manager_insert on public.branches;
drop policy if exists branches_owner_manager_update on public.branches;

create policy branches_owner_manager_insert
on public.branches for insert to authenticated
with check (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = branches.restaurant_id
    and s.role in ('owner', 'manager')
));

create policy branches_owner_manager_update
on public.branches for update to authenticated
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

-- One transaction updates the cashier account and its staff authorization.
-- Edge Functions call this with the service-role key only.
create or replace function public.manage_cashier_assignment(
  p_user_id uuid,
  p_restaurant_id uuid,
  p_branch_id uuid,
  p_active boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account_id uuid;
begin
  if p_user_id is null or p_restaurant_id is null or p_active is null then
    raise exception 'Invalid cashier assignment request';
  end if;

  select ca.id
    into v_account_id
  from public.cashier_accounts ca
  where ca.user_id = p_user_id
    and ca.restaurant_id = p_restaurant_id
  for update;

  if v_account_id is null then
    raise exception 'Cashier account not found';
  end if;

  if p_branch_id is not null and not exists (
    select 1 from public.branches b
    where b.id = p_branch_id
      and b.restaurant_id = p_restaurant_id
  ) then
    raise exception 'Cashier branch does not belong to restaurant';
  end if;

  if p_active and p_branch_id is null then
    raise exception 'An active cashier must have an assigned branch';
  end if;

  update public.cashier_accounts
  set branch_id = p_branch_id,
      is_active = p_active
  where id = v_account_id;

  if p_active then
    insert into public.staff(user_id, restaurant_id, branch_id, role)
    values (p_user_id, p_restaurant_id, p_branch_id, 'cashier')
    on conflict (user_id, restaurant_id)
    do update set branch_id = excluded.branch_id, role = 'cashier';
  else
    delete from public.staff
    where user_id = p_user_id
      and restaurant_id = p_restaurant_id
      and role = 'cashier';
  end if;
end;
$$;

revoke all on function public.manage_cashier_assignment(uuid, uuid, uuid, boolean) from public;
revoke all on function public.manage_cashier_assignment(uuid, uuid, uuid, boolean) from anon, authenticated;
grant execute on function public.manage_cashier_assignment(uuid, uuid, uuid, boolean) to service_role;

-- Cashier-only order creation requires an active account assigned to this exact branch.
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
  if v_invoice_number is null or length(v_invoice_number) > 80 then
    raise exception 'A valid invoice number is required';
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

  if v_restaurant_id is null or v_system_mode <> 'cashier_only' then
    raise exception 'Branch or cashier-only restaurant not found';
  end if;

  if not exists (
    select 1 from public.staff s
    join public.cashier_accounts ca
      on ca.user_id = s.user_id
     and ca.restaurant_id = s.restaurant_id
     and ca.branch_id = s.branch_id
    where s.user_id = auth.uid()
      and s.restaurant_id = v_restaurant_id
      and s.role = 'cashier'
      and s.branch_id = p_branch_id
      and ca.is_active = true
  ) then
    raise exception 'Active cashier assignment to this branch is required';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 0));
  v_order_day := (now() at time zone 'Asia/Riyadh')::date;

  select coalesce(max(o.number), 0) + 1
    into v_number
  from public.orders o
  where o.branch_id = p_branch_id
    and o.order_day = v_order_day;

  insert into public.orders (
    restaurant_id, branch_id, number, order_day, invoice_number, status, total_amount
  )
  values (
    v_restaurant_id, p_branch_id, v_number, v_order_day, v_invoice_number, 'preparing', 0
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

-- Cashier updates require an active account assigned to the order's exact branch.
create or replace function public.update_cashier_order(
  p_order_id uuid,
  p_status text default null,
  p_invoice_number text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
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
    if v_invoice_number is null or length(v_invoice_number) > 80 then
      raise exception 'A valid invoice number is required';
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

  if not exists (
    select 1 from public.staff s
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
    raise exception 'Active cashier assignment to this order branch is required';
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
$$;

revoke all on function public.update_cashier_order(uuid, text, text) from public;
grant execute on function public.update_cashier_order(uuid, text, text) to authenticated;

commit;
