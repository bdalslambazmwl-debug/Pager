-- Pager onboarding preflight: READ-ONLY, one query, no schema or data changes.
-- Run first on STAGING. Review the returned rows before designing any migration.
-- This query intentionally reports counts and metadata only; it does not expose emails,
-- passwords, tokens, invoice values, customer details, or secret keys.

with table_inventory as (
  select
    'table_inventory'::text as section,
    c.relname::text as item,
    jsonb_build_object(
      'exists', c.oid is not null,
      'rls_enabled', coalesce(c.relrowsecurity, false),
      'rls_forced', coalesce(c.relforcerowsecurity, false)
    ) as details
  from (values
    ('restaurants'), ('branches'), ('staff'), ('cashier_accounts'),
    ('orders'), ('order_items'), ('menu_categories'), ('menu_items'),
    ('subscriptions'), ('subscription_payments'), ('platform_admins')
  ) v(table_name)
  left join pg_namespace n on n.nspname = 'public'
  left join pg_class c on c.relnamespace = n.oid and c.relname = v.table_name
),
column_inventory as (
  select
    'columns'::text as section,
    c.table_name || '.' || c.column_name as item,
    jsonb_build_object(
      'data_type', c.data_type,
      'is_nullable', c.is_nullable,
      'column_default', c.column_default
    ) as details
  from information_schema.columns c
  where c.table_schema = 'public'
    and c.table_name in (
      'restaurants','branches','staff','cashier_accounts','orders','order_items',
      'menu_categories','menu_items','subscriptions','subscription_payments',
      'platform_admins'
    )
),
policy_inventory as (
  select
    'rls_policies'::text as section,
    p.tablename || '.' || p.policyname as item,
    jsonb_build_object(
      'command', p.cmd,
      'roles', p.roles,
      'using', p.qual,
      'with_check', p.with_check
    ) as details
  from pg_policies p
  where p.schemaname = 'public'
    and p.tablename in (
      'restaurants','branches','staff','cashier_accounts','orders',
      'order_items','menu_categories','menu_items','subscriptions',
      'subscription_payments','platform_admins'
    )
),
constraint_inventory as (
  select
    'constraints'::text as section,
    rel.relname || '.' || con.conname as item,
    jsonb_build_object(
      'type', con.contype,
      'validated', con.convalidated,
      'definition', pg_get_constraintdef(con.oid)
    ) as details
  from pg_constraint con
  join pg_class rel on rel.oid = con.conrelid
  join pg_namespace ns on ns.oid = rel.relnamespace
  where ns.nspname = 'public'
    and rel.relname in (
      'restaurants','branches','staff','cashier_accounts','orders',
      'order_items','menu_categories','menu_items','subscriptions',
      'subscription_payments','platform_admins'
    )
),
function_inventory as (
  select
    'security_functions'::text as section,
    p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' as item,
    jsonb_build_object(
      'security_definer', p.prosecdef,
      'volatility', p.provolatile,
      'search_path', p.proconfig,
      'execute_acl', coalesce(p.proacl::text, 'default'),
      'definition',
        case when p.proname in ('create_customer_order', 'enforce_cashier_account_limit')
          then pg_get_functiondef(p.oid)
          else null
        end
    ) as details
  from pg_proc p
  join pg_namespace ns on ns.oid = p.pronamespace
  where ns.nspname = 'public'
    and p.proname in (
      'is_platform_admin','my_restaurants','is_active_cashier_for_branch',
      'manage_cashier_assignment','manage_cashier_assignment_v2',
      'create_cashier_only_order','create_customer_order','public_menu_by_slug',
      'order_status_by_token','update_cashier_order',
      'customer_invoice_status_by_token','customer_google_review_url_by_token',
      'owner_update_google_review_url','admin_update_restaurant_modes',
      'guard_customer_order_mode','guard_restaurant_platform_modes',
      'guard_branch_restaurant_ownership','pager_enforce_cashier_account_limit',
      'enforce_cashier_account_limit'
    )
),
trigger_inventory as (
  select
    'database_triggers'::text as section,
    n.nspname || '.' || rel.relname || '.' || t.tgname as item,
    jsonb_build_object(
      'enabled', t.tgenabled,
      'definition', pg_get_triggerdef(t.oid, true)
    ) as details
  from pg_trigger t
  join pg_class rel on rel.oid = t.tgrelid
  join pg_namespace n on n.oid = rel.relnamespace
  where n.nspname = 'public'
    and not t.tgisinternal
    and (
      (rel.relname = 'cashier_accounts' and t.tgname in (
        'pager_cashier_account_limit_before_write',
        'cashier_accounts_limit_before_write'
      ))
      or (rel.relname = 'orders' and t.tgname = 'orders_guard_customer_order_mode')
    )
),
staff_summary as (
  select
    'data_preflight'::text as section,
    'staff_cashiers'::text as item,
    jsonb_build_object(
      'cashier_staff_rows',
        count(*) filter (where to_jsonb(s)->>'role' = 'cashier'),
      'cashier_rows_without_branch',
        count(*) filter (
          where to_jsonb(s)->>'role' = 'cashier'
            and nullif(to_jsonb(s)->>'branch_id', '') is null
        ),
      'staff_rows_total', count(*)
    ) as details
  from public.staff s
),
restaurant_summary as (
  select
    'data_preflight'::text as section,
    'restaurant_modes'::text as item,
    jsonb_build_object(
      'restaurants_total', count(*),
      'cashier_only_count',
        count(*) filter (where to_jsonb(r)->>'system_mode' = 'cashier_only'),
      'online_cashier_count',
        count(*) filter (where to_jsonb(r)->>'system_mode' = 'online_cashier'),
      'self_service_count',
        count(*) filter (where to_jsonb(r)->>'management_mode' = 'self_service'),
      'managed_by_platform_count',
        count(*) filter (where to_jsonb(r)->>'management_mode' = 'managed_by_raneen')
    ) as details
  from public.restaurants r
),
cashier_account_summary as (
  select
    'data_preflight'::text as section,
    'cashier_account_assignments'::text as item,
    jsonb_build_object(
      'cashier_accounts_total', count(*),
      'accounts_without_branch',
        count(*) filter (where ca.branch_id is null),
      'accounts_without_staff_link',
        count(*) filter (
          where not exists (
            select 1 from public.staff s
            where s.user_id = ca.user_id
              and s.restaurant_id = ca.restaurant_id
              and s.role = 'cashier'
          )
        ),
      'accounts_with_branch_mismatch',
        count(*) filter (
          where ca.branch_id is not null and not exists (
            select 1 from public.branches b
            where b.id = ca.branch_id
              and b.restaurant_id = ca.restaurant_id
          )
        ),
      'accounts_with_staff_branch_mismatch',
        count(*) filter (
          where exists (
            select 1 from public.staff s
            where s.user_id = ca.user_id
              and s.restaurant_id = ca.restaurant_id
              and s.role = 'cashier'
              and s.branch_id is distinct from ca.branch_id
          )
        ),
      'staff_cashiers_without_matching_account',
        (select count(*) from public.staff s
         where s.role = 'cashier'
           and not exists (
             select 1 from public.cashier_accounts ca2
             where ca2.user_id = s.user_id
               and ca2.restaurant_id = s.restaurant_id
               and ca2.branch_id is not distinct from s.branch_id
           ))
    ) as details
  from public.cashier_accounts ca
),
orders_branch_integrity as (
  select
    'data_preflight'::text as section,
    'orders_branch_integrity'::text as item,
    jsonb_build_object(
      'orders_total', count(*),
      'orders_without_branch', count(*) filter (where o.branch_id is null),
      'orders_with_branch_restaurant_mismatch',
        count(*) filter (
          where o.branch_id is not null
            and not exists (
              select 1 from public.branches b
              where b.id = o.branch_id
                and b.restaurant_id = o.restaurant_id
            )
        )
    ) as details
  from public.orders o
),
cashier_branch_capacity as (
  select
    'data_preflight'::text as section,
    'cashier_branch_capacity'::text as item,
    jsonb_build_object(
      'assigned_branches_total', count(*),
      'branches_over_two_cashiers', count(*) filter (where total_count > 2),
      'maximum_cashiers_on_one_branch', coalesce(max(total_count), 0),
      'cashier_accounts_in_assigned_branches', coalesce(sum(total_count), 0),
      'active_accounts_in_assigned_branches', coalesce(sum(active_count), 0),
      'inactive_accounts_in_assigned_branches', coalesce(sum(inactive_count), 0)
    ) as details
  from (
    select
      branch_id,
      count(*) as total_count,
      count(*) filter (where is_active is true) as active_count,
      count(*) filter (where is_active is false) as inactive_count
    from public.cashier_accounts
    where branch_id is not null
    group by branch_id
  ) branch_counts
)
select section, item, details from table_inventory
union all
select section, item, details from column_inventory
union all
select section, item, details from policy_inventory
union all
select section, item, details from constraint_inventory
union all
select section, item, details from function_inventory
union all
select section, item, details from staff_summary
union all
select section, item, details from restaurant_summary
union all
select section, item, details from cashier_account_summary
union all
select section, item, details from cashier_branch_capacity
union all
select section, item, details from orders_branch_integrity
union all
select section, item, details from trigger_inventory
order by section, item;
