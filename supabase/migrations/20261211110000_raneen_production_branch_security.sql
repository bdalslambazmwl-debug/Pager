-- Raneen production preparation: branch isolation, cashier assignment RPCs and order guards.
-- PREPARATION ONLY. Do not apply to production without explicit approval.
-- This migration replaces permissive policies that otherwise OR together with narrower policies.

begin;

-- Confirm that all existing non-null order branch references belong to their restaurant
-- before installing the composite integrity constraint.
do $$
begin
  if exists (
    select 1
    from public.orders o
    left join public.branches b
      on b.id = o.branch_id
     and b.restaurant_id = o.restaurant_id
    where o.branch_id is not null
      and b.id is null
  ) then
    raise exception 'Cannot enable branch isolation: existing orders contain a branch from another restaurant or a missing branch';
  end if;
end $$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.orders'::regclass
      and conname = 'orders_branch_restaurant_fkey'
  ) then
    alter table public.orders
      add constraint orders_branch_restaurant_fkey
      foreign key (branch_id, restaurant_id)
      references public.branches(id, restaurant_id)
      on delete restrict
      not valid;
  end if;
end $$;

alter table public.orders
  validate constraint orders_branch_restaurant_fkey;

alter table public.staff
  validate constraint staff_branch_restaurant_fkey;

-- Atomic cashier assignment used only by the trusted cashier-management Edge Function.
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

  if p_branch_id is null then
    raise exception 'Cashier branch is required';
  end if;

  if not exists (
    select 1 from public.branches b
    where b.id = p_branch_id
      and b.restaurant_id = p_restaurant_id
  ) then
    raise exception 'Cashier branch does not belong to restaurant';
  end if;

  -- The table trigger serializes allocations per branch and counts inactive accounts too.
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

revoke all on function public.manage_cashier_assignment(uuid, uuid, uuid, boolean) from public, anon, authenticated;
grant execute on function public.manage_cashier_assignment(uuid, uuid, uuid, boolean) to service_role;

-- Safe RLS helper: inspect the private cashier registry without granting
-- authenticated users direct SELECT access to cashier_accounts.
create or replace function public.is_active_cashier_for_branch(
  p_restaurant_id uuid,
  p_branch_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $is_active_cashier$
  select exists (
    select 1
    from public.staff s
    join public.cashier_accounts ca
      on ca.user_id = s.user_id
     and ca.restaurant_id = s.restaurant_id
     and ca.branch_id = s.branch_id
    where s.user_id = auth.uid()
      and s.restaurant_id = p_restaurant_id
      and s.branch_id = p_branch_id
      and s.role = 'cashier'
      and ca.is_active = true
  );
$is_active_cashier$;

revoke all on function public.is_active_cashier_for_branch(uuid, uuid) from public, anon;
grant execute on function public.is_active_cashier_for_branch(uuid, uuid) to authenticated;


-- Enforce cashier-only mode at the database boundary as well as in the UI.
-- Online/customer order RPCs cannot create orders for a cashier-only restaurant.
-- The only permitted insert shape is a zero-total invoice order by an active
-- cashier assigned to the exact branch (used by create_cashier_only_order).
create or replace function public.guard_cashier_only_order_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $guard_cashier_only$
declare
  v_system_mode text;
begin
  select r.system_mode
    into v_system_mode
  from public.restaurants r
  where r.id = new.restaurant_id;

  if v_system_mode = 'cashier_only' then
    if auth.uid() is null
       or new.branch_id is null
       or new.invoice_number is null
       or new.total_amount is distinct from 0
       or new.status is distinct from 'preparing'
       or not public.is_active_cashier_for_branch(new.restaurant_id, new.branch_id)
    then
      raise exception 'This restaurant accepts new orders from its assigned active cashier only';
    end if;
  end if;

  return new;
end;
$guard_cashier_only$;

revoke all on function public.guard_cashier_only_order_insert() from public, anon, authenticated;

drop trigger if exists guard_cashier_only_order_insert on public.orders;
create trigger guard_cashier_only_order_insert
before insert on public.orders
for each row
execute function public.guard_cashier_only_order_insert();

-- Branch visibility: owners/managers see all restaurant branches; cashiers see only theirs.
drop policy if exists b_all on public.branches;
drop policy if exists branches_staff_read on public.branches;
drop policy if exists branches_owner_manager_select on public.branches;
drop policy if exists branches_owner_manager_insert on public.branches;
drop policy if exists branches_owner_manager_update on public.branches;

create policy branches_owner_manager_select
on public.branches for select to authenticated
using (
  exists (
    select 1 from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = branches.restaurant_id
      and s.role in ('owner', 'manager')
  )
);

create policy branches_cashier_own_branch_select
on public.branches for select to authenticated
using (
  public.is_active_cashier_for_branch(branches.restaurant_id, branches.id)
);

create policy branches_owner_manager_insert
on public.branches for insert to authenticated
with check (
  exists (
    select 1
    from public.staff s
    join public.restaurants r on r.id = s.restaurant_id
    where s.user_id = auth.uid()
      and s.restaurant_id = branches.restaurant_id
      and s.role in ('owner', 'manager')
      and r.management_mode = 'self_service'
  )
);

create policy branches_owner_manager_update
on public.branches for update to authenticated
using (
  exists (
    select 1
    from public.staff s
    join public.restaurants r on r.id = s.restaurant_id
    where s.user_id = auth.uid()
      and s.restaurant_id = branches.restaurant_id
      and s.role in ('owner', 'manager')
      and r.management_mode = 'self_service'
  )
)
with check (
  exists (
    select 1
    from public.staff s
    join public.restaurants r on r.id = s.restaurant_id
    where s.user_id = auth.uid()
      and s.restaurant_id = branches.restaurant_id
      and s.role in ('owner', 'manager')
      and r.management_mode = 'self_service'
  )
);

-- Managed-by-Raneen restaurants are read-only to their restaurant staff.
-- Preserve staff reads while removing the old restaurant-wide ALL policies.
drop policy if exists categories_restaurant_staff on public.menu_categories;
drop policy if exists categories_staff_read on public.menu_categories;
drop policy if exists categories_owner_manager_manage on public.menu_categories;

create policy categories_staff_read
on public.menu_categories for select to authenticated
using (restaurant_id in (select public.my_restaurants()));

create policy categories_owner_manager_manage
on public.menu_categories for all to authenticated
using (
  exists (
    select 1
    from public.staff s
    join public.restaurants r on r.id = s.restaurant_id
    where s.user_id = auth.uid()
      and s.restaurant_id = menu_categories.restaurant_id
      and s.role in ('owner', 'manager')
      and r.management_mode = 'self_service'
  )
)
with check (
  exists (
    select 1
    from public.staff s
    join public.restaurants r on r.id = s.restaurant_id
    where s.user_id = auth.uid()
      and s.restaurant_id = menu_categories.restaurant_id
      and s.role in ('owner', 'manager')
      and r.management_mode = 'self_service'
  )
);

drop policy if exists items_restaurant_staff on public.menu_items;
drop policy if exists items_staff_read on public.menu_items;
drop policy if exists items_owner_manager_manage on public.menu_items;

create policy items_staff_read
on public.menu_items for select to authenticated
using (restaurant_id in (select public.my_restaurants()));

create policy items_owner_manager_manage
on public.menu_items for all to authenticated
using (
  exists (
    select 1
    from public.staff s
    join public.restaurants r on r.id = s.restaurant_id
    where s.user_id = auth.uid()
      and s.restaurant_id = menu_items.restaurant_id
      and s.role in ('owner', 'manager')
      and r.management_mode = 'self_service'
  )
)
with check (
  exists (
    select 1
    from public.staff s
    join public.restaurants r on r.id = s.restaurant_id
    where s.user_id = auth.uid()
      and s.restaurant_id = menu_items.restaurant_id
      and s.role in ('owner', 'manager')
      and r.management_mode = 'self_service'
  )
);

-- The production table grants do not include UPDATE on restaurants.
-- Use narrow SECURITY DEFINER RPCs rather than broadening direct table writes.
create or replace function public.owner_update_google_review_url(
  p_restaurant_id uuid,
  p_google_review_url text
)
returns void
language plpgsql
security definer
set search_path = ''
as $owner_review$
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_restaurant_id is null then raise exception 'Restaurant is required'; end if;
  if p_google_review_url is not null and (
    length(p_google_review_url) > 2048
    or p_google_review_url !~* '^https://'
  ) then
    raise exception 'A valid HTTPS review URL is required';
  end if;

  update public.restaurants r
  set google_review_url = p_google_review_url
  where r.id = p_restaurant_id
    and r.management_mode = 'self_service'
    and exists (
      select 1 from public.staff s
      where s.user_id = auth.uid()
        and s.restaurant_id = r.id
        and s.role in ('owner', 'manager')
    );

  if not found then
    raise exception 'Restaurant not found or owner management is disabled';
  end if;
end;
$owner_review$;

revoke all on function public.owner_update_google_review_url(uuid, text) from public, anon;
grant execute on function public.owner_update_google_review_url(uuid, text) to authenticated;

create or replace function public.admin_update_restaurant_modes(
  p_restaurant_id uuid,
  p_system_mode text default null,
  p_management_mode text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $admin_modes$
begin
  if auth.uid() is null or not public.is_platform_admin() then
    raise exception 'Platform administrator access required';
  end if;
  if p_restaurant_id is null
     or (p_system_mode is null and p_management_mode is null) then
    raise exception 'Restaurant and at least one mode are required';
  end if;
  if p_system_mode is not null
     and p_system_mode not in ('online_cashier', 'cashier_only') then
    raise exception 'Invalid system mode';
  end if;
  if p_management_mode is not null
     and p_management_mode not in ('self_service', 'managed_by_raneen') then
    raise exception 'Invalid management mode';
  end if;

  update public.restaurants r
  set system_mode = coalesce(p_system_mode, r.system_mode),
      management_mode = coalesce(p_management_mode, r.management_mode)
  where r.id = p_restaurant_id;

  if not found then raise exception 'Restaurant not found'; end if;
end;
$admin_modes$;

revoke all on function public.admin_update_restaurant_modes(uuid, text, text) from public, anon;
grant execute on function public.admin_update_restaurant_modes(uuid, text, text) to authenticated;

-- Orders: owner/manager see all restaurant orders; active cashiers see only their branch.
-- Cashier status changes remain restricted to update_cashier_order RPC.
drop policy if exists o_all on public.orders;
drop policy if exists orders_staff_read on public.orders;
drop policy if exists orders_owner_manager_read on public.orders;
drop policy if exists orders_cashier_branch_read on public.orders;
drop policy if exists orders_owner_manager_update on public.orders;

create policy orders_owner_manager_read
on public.orders for select to authenticated
using (
  exists (
    select 1 from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = orders.restaurant_id
      and s.role in ('owner', 'manager')
  )
);

create policy orders_cashier_branch_read
on public.orders for select to authenticated
using (
  public.is_active_cashier_for_branch(orders.restaurant_id, orders.branch_id)
);

create policy orders_owner_manager_update
on public.orders for update to authenticated
using (
  exists (
    select 1 from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = orders.restaurant_id
      and s.role in ('owner', 'manager')
  )
)
with check (
  exists (
    select 1 from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = orders.restaurant_id
      and s.role in ('owner', 'manager')
  )
);

-- Remove the old restaurant-wide order-items read policy. A cashier may read
-- items only when the parent order belongs to the cashier's assigned branch.
drop policy if exists staff_read_order_items on public.order_items;
drop policy if exists order_items_staff_read on public.order_items;
drop policy if exists order_items_branch_scoped_read on public.order_items;

create policy order_items_branch_scoped_read
on public.order_items for select to authenticated
using (
  public.is_platform_admin()
  or exists (
    select 1
    from public.orders o
    join public.staff s
      on s.restaurant_id = o.restaurant_id
     and s.user_id = auth.uid()
    where o.id = order_items.order_id
      and (
        s.role in ('owner', 'manager')
        or (
          s.role = 'cashier'
          and public.is_active_cashier_for_branch(o.restaurant_id, o.branch_id)
        )
      )
  )
);

-- Server-side guard: only active cashier assigned to this branch can create.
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
  if auth.uid() is null then raise exception 'Authentication required'; end if;

  v_invoice_number := nullif(btrim(p_invoice_number), '');
  if v_invoice_number is null then raise exception 'Invoice number is required'; end if;
  if length(v_invoice_number) > 80 then raise exception 'Invoice number cannot exceed 80 characters'; end if;
  if p_branch_id is null then raise exception 'Branch is required'; end if;

  select b.restaurant_id, r.system_mode
    into v_restaurant_id, v_system_mode
  from public.branches b
  join public.restaurants r on r.id = b.restaurant_id
  where b.id = p_branch_id
  for update of b;

  if v_restaurant_id is null then raise exception 'Branch not found'; end if;
  if v_system_mode <> 'cashier_only' then
    raise exception 'This restaurant is not configured for cashier-only orders';
  end if;

  if not exists (
    select 1 from public.staff s
    join public.cashier_accounts ca
      on ca.user_id = s.user_id
     and ca.restaurant_id = s.restaurant_id
     and ca.branch_id = s.branch_id
     and ca.is_active = true
    where s.restaurant_id = v_restaurant_id
      and s.user_id = auth.uid()
      and s.role = 'cashier'
      and s.branch_id = p_branch_id
  ) then
    raise exception 'Active cashier is not assigned to this branch';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 0));
  v_order_day := (now() at time zone 'Asia/Riyadh')::date;

  select coalesce(max(o.number), 0) + 1 into v_number
  from public.orders o
  where o.branch_id = p_branch_id and o.order_day = v_order_day;

  insert into public.orders (
    restaurant_id, branch_id, number, order_day, invoice_number, status, total_amount
  ) values (
    v_restaurant_id, p_branch_id, v_number, v_order_day,
    v_invoice_number, 'preparing', 0
  ) returning id, token into v_order_id, v_token;

  return jsonb_build_object(
    'order_id', v_order_id,
    'number', v_number,
    'token', v_token,
    'invoice_number', v_invoice_number,
    'status', 'preparing'
  );
end;
$$;

revoke all on function public.create_cashier_only_order(uuid, text) from public, anon;
grant execute on function public.create_cashier_only_order(uuid, text) to authenticated;

-- Server-side guard: only active cashier assigned to the order's exact branch can update it.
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
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_order_id is null then raise exception 'Order is required'; end if;
  if p_status is not null and p_status not in ('ready', 'collected') then
    raise exception 'Invalid cashier status';
  end if;

  if p_invoice_number is not null then
    v_invoice_number := nullif(btrim(p_invoice_number), '');
    if v_invoice_number is null then raise exception 'Invoice number cannot be empty'; end if;
    if length(v_invoice_number) > 80 then raise exception 'Invoice number cannot exceed 80 characters'; end if;
  end if;
  if p_status is null and v_invoice_number is null then raise exception 'No update supplied'; end if;

  select o.restaurant_id, o.branch_id, o.status
    into v_restaurant_id, v_branch_id, v_current_status
  from public.orders o
  where o.id = p_order_id
  for update;

  if v_restaurant_id is null then raise exception 'Order not found'; end if;

  if not exists (
    select 1 from public.staff s
    join public.cashier_accounts ca
      on ca.user_id = s.user_id
     and ca.restaurant_id = s.restaurant_id
     and ca.branch_id = s.branch_id
     and ca.is_active = true
    where s.user_id = auth.uid()
      and s.restaurant_id = v_restaurant_id
      and s.role = 'cashier'
      and s.branch_id = v_branch_id
  ) then
    raise exception 'Active cashier is not assigned to this order branch';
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

revoke all on function public.update_cashier_order(uuid, text, text) from public, anon;
grant execute on function public.update_cashier_order(uuid, text, text) to authenticated;

commit;
