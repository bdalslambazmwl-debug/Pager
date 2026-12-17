-- Pager: prevent branch deletion from orphaning assigned cashier accounts or staff.
-- The prior ON DELETE SET NULL action conflicts with the cashier-account trigger,
-- which correctly rejects NULL branch_id. RESTRICT makes the behavior explicit:
-- reassign/remove branch-scoped staff and cashier accounts before deleting a branch.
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
  on delete restrict;

alter table public.staff
  drop constraint staff_branch_restaurant_fkey;

alter table public.staff
  add constraint staff_branch_restaurant_fkey
  foreign key (branch_id, restaurant_id)
  references public.branches(id, restaurant_id)
  on delete restrict;

commit;
