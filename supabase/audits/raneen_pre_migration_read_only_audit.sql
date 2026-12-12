-- Raneen pre-migration audit (READ ONLY).
-- Run this BEFORE either production-preparation migration, against STAGING first.
-- It only reads schema and data. It does not insert, update, delete, or alter anything.
-- Review cashier rows with missing/wrong branches and the complete policy list before proceeding.

select
  'cashier_branch_assignments' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'user_id', s.user_id,
      'restaurant_id', s.restaurant_id,
      'branch_id', (to_jsonb(s)->>'branch_id'),
      'branch_exists_for_restaurant', b.id is not null
    ) order by s.restaurant_id, s.user_id),
    '[]'::jsonb
  ) as details
from public.staff s
left join public.branches b
  on b.id::text = (to_jsonb(s)->>'branch_id')
 and b.restaurant_id = s.restaurant_id
where s.role = 'cashier'

union all

select
  'cashier_assignment_summary' as section,
  jsonb_build_object(
    'total_cashier_staff', count(*),
    'cashiers_without_branch', count(*) filter (where (to_jsonb(s)->>'branch_id') is null),
    'cashiers_with_wrong_or_missing_branch',
      count(*) filter (where (to_jsonb(s)->>'branch_id') is not null and b.id is null)
  ) as details
from public.staff s
left join public.branches b
  on b.id::text = (to_jsonb(s)->>'branch_id')
 and b.restaurant_id = s.restaurant_id
where s.role = 'cashier'

union all

select
  'cashier_count_per_branch' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'restaurant_id', branch_counts.restaurant_id,
      'branch_id', branch_counts.branch_id,
      'branch_name', branch_counts.branch_name,
      'cashier_count', branch_counts.cashier_count,
      'exceeds_two_cashier_limit', branch_counts.cashier_count > 2
    ) order by branch_counts.restaurant_id, branch_counts.branch_name),
    '[]'::jsonb
  ) as details
from (
  select
    b.restaurant_id,
    b.id as branch_id,
    b.name as branch_name,
    count(s.user_id) as cashier_count
  from public.branches b
  left join public.staff s
    on (to_jsonb(s)->>'branch_id') = b.id::text
   and s.restaurant_id = b.restaurant_id
   and s.role = 'cashier'
  group by b.restaurant_id, b.id, b.name
) as branch_counts

union all

select
  'orders_branch_integrity' as section,
  jsonb_build_object(
    'orders_with_null_branch', count(*) filter (where o.branch_id is null),
    'orders_with_wrong_or_missing_restaurant_branch',
      count(*) filter (where o.branch_id is not null and b.id is null)
  ) as details
from public.orders o
left join public.branches b
  on b.id = o.branch_id
 and b.restaurant_id = o.restaurant_id

union all

select
  'existing_rls_policies' as section,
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
    'menu_categories', 'menu_items', 'restaurants', 'staff'
  )

union all

select
  'legacy_cashier_index' as section,
  jsonb_build_object(
    'old_one_cashier_per_restaurant_index_exists',
    to_regclass('public.staff_one_cashier_per_restaurant') is not null
  ) as details

union all

select
  'database_version' as section,
  jsonb_build_object(
    'version', current_setting('server_version'),
    'server_version_num', current_setting('server_version_num')::integer,
    'supports_column_list_set_null', current_setting('server_version_num')::integer >= 150000
  ) as details

union all

select
  'required_columns' as section,
  coalesce(
    jsonb_agg(jsonb_build_object(
      'table_name', expected.table_name,
      'column_name', expected.column_name,
      'exists', c.column_name is not null,
      'data_type', c.data_type,
      'is_nullable', c.is_nullable
    ) order by expected.table_name, expected.column_name),
    '[]'::jsonb
  ) as details
from (values
  ('restaurants','id'),
  ('restaurants','system_mode'),
  ('restaurants','management_mode'),
  ('restaurants','google_review_url'),
  ('branches','id'),
  ('branches','restaurant_id'),
  ('branches','name'),
  ('staff','user_id'),
  ('staff','restaurant_id'),
  ('staff','role'),
  ('staff','branch_id'),
  ('orders','id'),
  ('orders','restaurant_id'),
  ('orders','branch_id'),
  ('orders','invoice_number'),
  ('orders','total_amount'),
  ('orders','status'),
  ('orders','token'),
  ('order_items','order_id'),
  ('menu_categories','restaurant_id'),
  ('menu_items','restaurant_id')
) as expected(table_name, column_name)
left join information_schema.columns c
  on c.table_schema = 'public'
 and c.table_name = expected.table_name
 and c.column_name = expected.column_name

union all

select
  'existing_relevant_constraints' as section,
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
  and t.relname in ('restaurants','branches','staff','orders')
;