-- Pager: enforce role- and branch-scoped access for staff-facing tables.
-- Replaces legacy restaurant-wide permissive policies that allowed cashiers
-- to read across branches. Order writes remain through validated SECURITY DEFINER RPCs.
-- Cashier reads require an active cashier_accounts row assigned to the same branch.

begin;

-- Remove legacy permissive policies. PostgreSQL combines permissive policies with OR.
drop policy if exists o_all on public.orders;
drop policy if exists b_all on public.branches;
drop policy if exists staff_read_order_items on public.order_items;
drop policy if exists order_items_staff_read on public.order_items;

-- Branch visibility: owners/managers see their restaurant branches;
-- cashiers see only their assigned branch.
drop policy if exists branches_staff_read on public.branches;
create policy branches_staff_read
on public.branches for select to authenticated
using (exists (
  select 1
  from public.staff s
  where s.user_id = (select auth.uid())
    and s.restaurant_id = branches.restaurant_id
    and (
      s.role in ('owner', 'manager')
      or (s.role = 'cashier' and s.branch_id = branches.id)
    )
));

-- Only owners/managers may create or edit branches. No staff DELETE policy is added.
drop policy if exists branches_owner_manager_insert on public.branches;
create policy branches_owner_manager_insert
on public.branches for insert to authenticated
with check (exists (
  select 1
  from public.staff s
  join public.restaurants r on r.id = s.restaurant_id
  where s.user_id = (select auth.uid())
    and s.restaurant_id = branches.restaurant_id
    and s.role in ('owner', 'manager')
    and r.management_mode = 'self_service'
));

drop policy if exists branches_owner_manager_update on public.branches;
create policy branches_owner_manager_update
on public.branches for update to authenticated
using (exists (
  select 1
  from public.staff s
  join public.restaurants r on r.id = s.restaurant_id
  where s.user_id = (select auth.uid())
    and s.restaurant_id = branches.restaurant_id
    and s.role in ('owner', 'manager')
    and r.management_mode = 'self_service'
))
with check (exists (
  select 1
  from public.staff s
  join public.restaurants r on r.id = s.restaurant_id
  where s.user_id = (select auth.uid())
    and s.restaurant_id = branches.restaurant_id
    and s.role in ('owner', 'manager')
    and r.management_mode = 'self_service'
));

-- Owners/managers can read restaurant orders. Cashiers can read only orders
-- in their assigned branch while their matching cashier account is active.
drop policy if exists orders_staff_read on public.orders;
create policy orders_staff_read
on public.orders for select to authenticated
using (exists (
  select 1
  from public.staff s
  where s.user_id = (select auth.uid())
    and s.restaurant_id = orders.restaurant_id
    and (
      s.role in ('owner', 'manager')
      or (
        s.role = 'cashier'
        and s.branch_id = orders.branch_id
        and exists (
          select 1
          from public.cashier_accounts ca
          where ca.user_id = s.user_id
            and ca.restaurant_id = s.restaurant_id
            and ca.branch_id = s.branch_id
            and ca.is_active = true
        )
      )
    )
));

-- Order items inherit the same active, branch-scoped visibility as their parent order.
create policy staff_read_order_items
on public.order_items for select to authenticated
using (exists (
  select 1
  from public.orders o
  join public.staff s
    on s.restaurant_id = o.restaurant_id
   and s.user_id = (select auth.uid())
  where o.id = order_items.order_id
    and (
      s.role in ('owner', 'manager')
      or (
        s.role = 'cashier'
        and s.branch_id = o.branch_id
        and exists (
          select 1
          from public.cashier_accounts ca
          where ca.user_id = s.user_id
            and ca.restaurant_id = s.restaurant_id
            and ca.branch_id = s.branch_id
            and ca.is_active = true
        )
      )
    )
));

-- Keep platform-admin access explicit after removing the broad staff policies.
drop policy if exists order_items_platform_admin on public.order_items;
create policy order_items_platform_admin
on public.order_items for all to authenticated
using ((select public.is_platform_admin()))
with check ((select public.is_platform_admin()));

commit;
