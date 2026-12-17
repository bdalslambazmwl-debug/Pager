-- Pager branch-isolation post-apply verification.
-- READ ONLY: run after the prerequisite cashier-branch migrations and
-- 20261216150000_enforce_branch_scoped_rls.sql have been applied to STAGING.
-- Reports metadata only; no customer data, tokens, invoices, or secrets.

with checks as (
  select
    'staff.branch_id exists'::text as check_name,
    exists (
      select 1 from information_schema.columns
      where table_schema = 'public'
        and table_name = 'staff'
        and column_name = 'branch_id'
    ) as passed,
    'Required for cashier-to-branch authorization'::text as note
  union all
  select
    'orders RLS enabled',
    coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.orders')), false),
    'Orders must have RLS enabled'
  union all
  select
    'branches RLS enabled',
    coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.branches')), false),
    'Branches must have RLS enabled'
  union all
  select
    'order_items RLS enabled',
    coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.order_items')), false),
    'Order items must have RLS enabled'
  union all
  select
    'legacy orders policy removed',
    not exists (
      select 1 from pg_policies
      where schemaname = 'public' and tablename = 'orders' and policyname = 'o_all'
    ),
    'The restaurant-wide permissive policy must be absent'
  union all
  select
    'legacy branches policy removed',
    not exists (
      select 1 from pg_policies
      where schemaname = 'public' and tablename = 'branches' and policyname = 'b_all'
    ),
    'The restaurant-wide permissive policy must be absent'
  union all
  select
    'branch-scoped orders read policy exists',
    exists (
      select 1 from pg_policies
      where schemaname = 'public' and tablename = 'orders'
        and policyname = 'orders_staff_read' and cmd = 'SELECT'
    ),
    'Cashier reads must be constrained to staff.branch_id'
  union all
  select
    'managed restaurants block owner branch writes',
    exists (
      select 1 from pg_policies
      where schemaname = 'public' and tablename = 'branches'
        and policyname = 'branches_owner_manager_insert'
        and with_check ilike '%management_mode%'
        and with_check ilike '%self_service%'
    )
    and exists (
      select 1 from pg_policies
      where schemaname = 'public' and tablename = 'branches'
        and policyname = 'branches_owner_manager_update'
        and qual ilike '%management_mode%'
        and qual ilike '%self_service%'
        and with_check ilike '%management_mode%'
        and with_check ilike '%self_service%'
    ),
    'Owners and managers must not edit branches when management_mode is managed_by_raneen'
  union all
  select
    'branch-scoped branches read policy exists',
    exists (
      select 1 from pg_policies
      where schemaname = 'public' and tablename = 'branches'
        and policyname = 'branches_staff_read' and cmd = 'SELECT'
    ),
    'Cashiers should see only their assigned branch'
  union all
  select
    'order-items policy layout enforces parent-order scope and platform-admin access',
    (
      (
        exists (
          select 1 from pg_policies
          where schemaname = 'public' and tablename = 'order_items'
            and policyname = 'staff_read_order_items'
            and cmd = 'SELECT'
            and qual ilike '%orders%'
            and qual ilike '%branch_id%'
        )
        and exists (
          select 1 from pg_policies
          where schemaname = 'public' and tablename = 'order_items'
            and policyname = 'order_items_platform_admin'
            and cmd = 'ALL'
            and qual ilike '%is_platform_admin%'
            and with_check ilike '%is_platform_admin%'
        )
      )
      or
      exists (
        select 1 from pg_policies
        where schemaname = 'public' and tablename = 'order_items'
          and policyname = 'order_items_staff_read'
          and cmd = 'SELECT'
          and qual ilike '%is_platform_admin%'
          and qual ilike '%orders%'
          and qual ilike '%branch_id%'
          and qual ilike '%is_active_cashier_for_branch%'
      )
    ),
    'Accepts split or unified policies only when parent-order branch scope and platform-admin access are both enforced'
  union all
  select
    'cashier-only mode blocks customer online order inserts',
    exists (
      select 1
      from pg_trigger t
      join pg_class c on c.oid = t.tgrelid
      join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public'
        and c.relname = 'orders'
        and t.tgname = 'orders_guard_customer_order_mode'
        and not t.tgisinternal
    ),
    'Direct calls to customer-order RPCs must not bypass cashier-only mode'
  union all
  select
    'cashier_accounts branch FK is deferred and blocks orphaning',
    exists (
      select 1 from pg_constraint
      where conrelid = 'public.cashier_accounts'::regclass
        and conname = 'cashier_accounts_branch_restaurant_fkey'
        and contype = 'f'
        and confdeltype = 'a'
        and condeferrable
        and condeferred
    ),
    'Branch deletion must fail at transaction end if cashier accounts remain assigned'
  union all
  select
    'staff branch FK is deferred and blocks orphaning',
    exists (
      select 1 from pg_constraint
      where conrelid = 'public.staff'::regclass
        and conname = 'staff_branch_restaurant_fkey'
        and contype = 'f'
        and confdeltype = 'a'
        and condeferrable
        and condeferred
    ),
    'Branch deletion must fail at transaction end if staff remain assigned'
  union all
  select
    'platform admin order-items policy exists',
    exists (
      select 1 from pg_policies
      where schemaname = 'public' and tablename = 'order_items'
        and policyname = 'order_items_platform_admin' and cmd = 'ALL'
    ),
    'Platform admin access remains explicit'
)
select check_name, passed, note
from checks
order by passed asc, check_name;
