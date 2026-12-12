-- Raneen post-migration audit (READ ONLY).
-- Run only after both production-prep migrations have been applied.
-- This query does not insert, update, delete, or alter any data.

select
  'schema' as section,
  jsonb_build_object(
    'restaurants_management_mode',
      exists (
        select 1 from information_schema.columns
        where table_schema = 'public' and table_name = 'restaurants'
          and column_name = 'management_mode'
      ),
    'staff_branch_id',
      exists (
        select 1 from information_schema.columns
        where table_schema = 'public' and table_name = 'staff'
          and column_name = 'branch_id'
      ),
    'cashier_accounts_table',
      to_regclass('public.cashier_accounts') is not null,
    'cashier_accounts_rls_enabled',
      coalesce((
        select c.relrowsecurity
        from pg_class c
        where c.oid = to_regclass('public.cashier_accounts')
      ), false),
    'old_one_cashier_per_restaurant_index_removed',
      to_regclass('public.staff_one_cashier_per_restaurant') is null
  ) as details

union all

select
  'rls_table_status' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'table_name', t.table_name,
      'exists', c.oid is not null,
      'rls_enabled', coalesce(c.relrowsecurity, false),
      'force_rls', coalesce(c.relforcerowsecurity, false)
    ) order by t.table_name),
    '[]'::jsonb
  ) as details
from (values
  ('restaurants'),
  ('branches'),
  ('staff'),
  ('orders'),
  ('order_items'),
  ('menu_categories'),
  ('menu_items'),
  ('cashier_accounts')
) as t(table_name)
left join pg_class c
  on c.oid = to_regclass('public.' || t.table_name)

union all

select
  'constraints' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'table_name', t.relname,
      'constraint_name', c.conname,
      'type', c.contype,
      'validated', c.convalidated,
      'definition', pg_get_constraintdef(c.oid)
    ) order by t.relname, c.conname),
    '[]'::jsonb
  ) as details
from pg_constraint c
join pg_class t on t.oid = c.conrelid
join pg_namespace n on n.oid = t.relnamespace
where n.nspname = 'public'
  and c.conname in (
    'staff_branch_restaurant_fkey',
    'cashier_accounts_branch_restaurant_fkey',
    'orders_branch_restaurant_fkey',
    'restaurants_management_mode_check'
  )

union all

select
  'policies' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'table_name', tablename,
      'policy_name', policyname,
      'command', cmd,
      'roles', roles,
      'using', qual,
      'with_check', with_check
    ) order by tablename, policyname),
    '[]'::jsonb
  ) as details
from pg_policies
where schemaname = 'public'
  and tablename in (
    'branches', 'orders', 'order_items',
    'menu_categories', 'menu_items', 'restaurants', 'staff', 'cashier_accounts'
  )

union all

select
  'cashier_functions' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'function', p.oid::regprocedure::text,
      'returns', pg_get_function_result(p.oid),
      'security_definer', p.prosecdef,
      'settings', p.proconfig,
      'authenticated_can_execute',
        has_function_privilege('authenticated', p.oid, 'EXECUTE'),
      'anon_can_execute',
        has_function_privilege('anon', p.oid, 'EXECUTE')
    ) order by p.proname),
    '[]'::jsonb
  ) as details
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in (
    'manage_cashier_assignment',
    'is_active_cashier_for_branch',
    'create_cashier_only_order',
    'update_cashier_order',
    'owner_update_google_review_url',
    'admin_update_restaurant_modes'
  )

union all

select
  'cashier_limit_trigger' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'trigger_name', tg.tgname,
      'enabled', tg.tgenabled,
      'definition', pg_get_triggerdef(tg.oid)
    ) order by tg.tgname),
    '[]'::jsonb
  ) as details
from pg_trigger tg
where tg.tgrelid = to_regclass('public.cashier_accounts')
  and not tg.tgisinternal

union all

select
  'cashier_only_insert_guard' as section,
  jsonb_build_object(
    'trigger_exists',
      exists (
        select 1 from pg_trigger tg
        where tg.tgrelid = to_regclass('public.orders')
          and tg.tgname = 'guard_cashier_only_order_insert'
          and not tg.tgisinternal
      ),
    'trigger_enabled',
      coalesce((
        select tg.tgenabled <> 'D'
        from pg_trigger tg
        where tg.tgrelid = to_regclass('public.orders')
          and tg.tgname = 'guard_cashier_only_order_insert'
          and not tg.tgisinternal
      ), false),
    'trigger_function_security_definer',
      coalesce((
        select p.prosecdef
        from pg_trigger tg
        join pg_proc p on p.oid = tg.tgfoid
        where tg.tgrelid = to_regclass('public.orders')
          and tg.tgname = 'guard_cashier_only_order_insert'
          and not tg.tgisinternal
      ), false),
    'trigger_function_definition',
      (
        select pg_get_functiondef(p.oid)
        from pg_trigger tg
        join pg_proc p on p.oid = tg.tgfoid
        where tg.tgrelid = to_regclass('public.orders')
          and tg.tgname = 'guard_cashier_only_order_insert'
          and not tg.tgisinternal
      )
  ) as details

union all

select
  'customer_order_rpc_definitions' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'function', p.oid::regprocedure::text,
      'security_definer', p.prosecdef,
      'definition', pg_get_functiondef(p.oid)
    ) order by p.proname, p.oid),
    '[]'::jsonb
  ) as details
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('public_menu_by_slug', 'create_customer_order')

union all

select
  'cashier_accounts_by_branch' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'restaurant_id', x.restaurant_id,
      'branch_id', x.branch_id,
      'total_accounts', x.total_accounts,
      'active_accounts', x.active_accounts,
      'inactive_accounts', x.inactive_accounts,
      'within_two_account_limit', x.total_accounts <= 2
    ) order by x.restaurant_id, x.branch_id),
    '[]'::jsonb
  ) as details
from (
  select
    restaurant_id,
    branch_id,
    count(*) as total_accounts,
    count(*) filter (where is_active) as active_accounts,
    count(*) filter (where not is_active) as inactive_accounts
  from public.cashier_accounts
  group by restaurant_id, branch_id
) x

union all

select
  'integrity_and_privileges' as section,
  jsonb_build_object(
    'orders_with_missing_or_wrong_restaurant_branch',
      (
        select count(*)
        from public.orders o
        left join public.branches b
          on b.id = o.branch_id
         and b.restaurant_id = o.restaurant_id
        where o.branch_id is not null
          and b.id is null
      ),
    'active_cashier_accounts_without_matching_staff',
      (
        select count(*)
        from public.cashier_accounts ca
        left join public.staff s
          on s.user_id = ca.user_id
         and s.restaurant_id = ca.restaurant_id
         and s.branch_id = ca.branch_id
         and s.role = 'cashier'
        where ca.is_active = true
          and s.user_id is null
      ),
    'inactive_cashier_accounts_still_linked_in_staff',
      (
        select count(*)
        from public.cashier_accounts ca
        join public.staff s
          on s.user_id = ca.user_id
         and s.restaurant_id = ca.restaurant_id
         and s.role = 'cashier'
        where ca.is_active = false
      ),
    'staff_cashiers_without_active_account',
      (
        select count(*)
        from public.staff s
        left join public.cashier_accounts ca
          on ca.user_id = s.user_id
         and ca.restaurant_id = s.restaurant_id
         and ca.branch_id = s.branch_id
         and ca.is_active = true
        where s.role = 'cashier'
          and ca.user_id is null
      ),
    'authenticated_can_select_cashier_accounts',
      has_table_privilege('authenticated', 'public.cashier_accounts', 'SELECT'),
    'anon_can_select_cashier_accounts',
      has_table_privilege('anon', 'public.cashier_accounts', 'SELECT'),
    'authenticated_can_update_restaurants_directly',
      has_table_privilege('authenticated', 'public.restaurants', 'UPDATE')
  ) as details;
