-- Pager: prevent branch deletion from orphaning assigned cashier accounts or staff.
-- The previous ON DELETE SET NULL action conflicts with the cashier-account
-- trigger, which rejects a NULL branch_id. Deferred NO ACTION prevents branch
-- deletion while assignments remain, while allowing a whole restaurant and its
-- dependent rows to be deleted together through their restaurant-level cascades.
-- Existing rows are preserved; no account, staff, or order data is changed.

begin;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.cashier_accounts'::regclass
      and conname = 'cashier_accounts_branch_restaurant_fkey'
      and contype = 'f'
  ) then
    raise exception 'Required cashier_accounts branch foreign key is missing';
  end if;

  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.staff'::regclass
      and conname = 'staff_branch_restaurant_fkey'
      and contype = 'f'
  ) then
    raise exception 'Required staff branch foreign key is missing';
  end if;
end;
$$;

alter table public.cashier_accounts
  drop constraint cashier_accounts_branch_restaurant_fkey;

alter table public.cashier_accounts
  add constraint cashier_accounts_branch_restaurant_fkey
  foreign key (branch_id, restaurant_id)
  references public.branches(id, restaurant_id)
  on delete no action
  deferrable initially deferred;

alter table public.staff
  drop constraint staff_branch_restaurant_fkey;

alter table public.staff
  add constraint staff_branch_restaurant_fkey
  foreign key (branch_id, restaurant_id)
  references public.branches(id, restaurant_id)
  on delete no action
  deferrable initially deferred;

commit;
