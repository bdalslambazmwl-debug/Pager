-- Pager: remove the legacy duplicate cashier-account limit trigger.
-- Keeps pager_cashier_account_limit_before_write and its two-account limit.
-- This migration changes no cashier rows and does not alter the limit.
-- Apply to STAGING only after the reviewed read-only audit.

begin;

do $$
begin
  if not exists (
    select 1
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    join pg_proc p on p.oid = t.tgfoid
    where n.nspname = 'public'
      and c.relname = 'cashier_accounts'
      and t.tgname = 'pager_cashier_account_limit_before_write'
      and p.proname = 'pager_enforce_cashier_account_limit'
      and not t.tgisinternal
  ) then
    raise exception 'Expected Pager cashier limit trigger is missing; refusing to remove legacy protection';
  end if;
end;
$$;

drop trigger if exists cashier_accounts_limit_before_write
  on public.cashier_accounts;

drop function if exists public.enforce_cashier_account_limit();

commit;
