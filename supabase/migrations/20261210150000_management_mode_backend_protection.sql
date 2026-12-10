-- Raneen staging: enforce management_mode in database policies and cashier management.
-- Existing restaurant data, orders, and self-service behavior are preserved.
-- Platform-admin policies remain separate and continue to grant platform access.

begin;

-- Branches: owners/managers may manage branches only for self-service restaurants.
-- Keep the earlier safety rule that prevents deleting branches.
drop policy if exists branches_owner_manager_manage on public.branches;
drop policy if exists branches_owner_manager_insert on public.branches;
drop policy if exists branches_owner_manager_update on public.branches;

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

-- Menu categories: preserve full self-service management, block owner/manager writes
-- when the restaurant is managed by Raneen.
drop policy if exists categories_owner_manager_manage on public.menu_categories;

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

-- Menu items: same self-service-only rule.
drop policy if exists items_owner_manager_manage on public.menu_items;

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

-- Restaurant profile: owners/managers can update only while it remains self-service.
-- The WITH CHECK prevents them from changing management_mode themselves.
drop policy if exists restaurants_owner_manager_update on public.restaurants;

create policy restaurants_owner_manager_update
on public.restaurants for update to authenticated
using (
  management_mode = 'self_service'
  and exists (
    select 1
    from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = restaurants.id
      and s.role in ('owner', 'manager')
  )
)
with check (
  management_mode = 'self_service'
  and exists (
    select 1
    from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = restaurants.id
      and s.role in ('owner', 'manager')
  )
);

commit;
