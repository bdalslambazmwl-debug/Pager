-- Pager: enforce the agreed two-cashiers-per-branch rule.
-- Safe for existing data: does not delete or deactivate any cashier account.
-- New assignments or branch changes are blocked when another account already
-- occupies the target branch. Apply only to Staging after the earlier cashier
-- assignment migrations have been reviewed.

begin;

create or replace function public.pager_enforce_cashier_account_limit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_branch_id uuid;
  v_count integer;
begin
  if new.branch_id is null then
    raise exception 'Cashier account must be assigned to a branch';
  end if;

  select b.id into v_branch_id
  from public.branches b
  where b.id = new.branch_id
    and b.restaurant_id = new.restaurant_id
  for update;

  if v_branch_id is null then
    raise exception 'Cashier branch does not belong to restaurant';
  end if;

  select count(*) into v_count
  from public.cashier_accounts ca
  where ca.restaurant_id = new.restaurant_id
    and ca.branch_id = new.branch_id
    and (tg_op <> 'UPDATE' or ca.id <> new.id);

  if v_count >= 2 then
    raise exception 'A branch can have at most two cashier accounts';
  end if;

  return new;
end;
$$;

revoke all on function public.pager_enforce_cashier_account_limit()
  from public, anon, authenticated;

commit;
