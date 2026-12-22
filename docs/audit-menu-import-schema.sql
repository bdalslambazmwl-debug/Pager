-- Raneen menu-import readiness audit
-- READ ONLY: this script uses SELECT only. It does not create, alter, or delete anything.
-- Run in Supabase SQL Editor for the target project.

-- 1) Existing menu-related tables and columns
select
  c.table_schema,
  c.table_name,
  c.column_name,
  c.data_type,
  c.is_nullable,
  c.column_default
from information_schema.columns c
where c.table_schema = 'public'
  and c.table_name in ('restaurants','branches','menu_categories','menu_items','staff')
order by c.table_name, c.ordinal_position;

-- 2) RLS status for relevant public tables
select
  n.nspname as schema_name,
  c.relname as table_name,
  c.relrowsecurity as rls_enabled,
  c.relforcerowsecurity as rls_forced
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relkind = 'r'
  and c.relname in ('restaurants','branches','menu_categories','menu_items','staff')
order by c.relname;

-- 3) Existing policies for relevant tables and Storage objects
select
  schemaname,
  tablename,
  policyname,
  permissive,
  roles,
  cmd,
  qual,
  with_check
from pg_policies
where (schemaname = 'public' and tablename in ('restaurants','branches','menu_categories','menu_items','staff'))
   or (schemaname = 'storage' and tablename = 'objects')
order by schemaname, tablename, policyname;

-- 4) Storage buckets and their configured limits
select
  id,
  name,
  public,
  file_size_limit,
  allowed_mime_types
from storage.buckets
order by id;

-- 5) Existing RPC/function signatures touching menu ownership or menu writes
select
  n.nspname as schema_name,
  p.proname as function_name,
  pg_get_function_identity_arguments(p.oid) as arguments,
  pg_get_function_result(p.oid) as result_type,
  p.prosecdef as security_definer
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and (
    p.proname ilike '%menu%'
    or p.proname ilike '%item%'
    or p.proname ilike '%category%'
    or p.proname ilike '%restaurant%'
  )
order by p.proname, arguments;

-- 6) Constraints and indexes on menu tables (to design safe upsert/deduplication)
select
  tc.table_name,
  tc.constraint_name,
  tc.constraint_type,
  kcu.column_name
from information_schema.table_constraints tc
left join information_schema.key_column_usage kcu
  on kcu.constraint_schema = tc.constraint_schema
 and kcu.constraint_name = tc.constraint_name
 and kcu.table_name = tc.table_name
where tc.constraint_schema = 'public'
  and tc.table_name in ('restaurants','menu_categories','menu_items')
order by tc.table_name, tc.constraint_type, tc.constraint_name, kcu.ordinal_position;
