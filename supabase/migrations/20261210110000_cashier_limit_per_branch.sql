-- Enforce a maximum of two cashier accounts per branch (not per restaurant).
-- Staging only. Existing accounts and orders are not deleted or rewritten.
begin;

create or replace function public.enforce_cashier_account_limit()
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

  -- Serialize changes within the selected branch to prevent concurrent over-allocation.
  select b.id
    into v_branch_id
  from public.branches b
  where b.id = new.branch_id
    and b.restaurant_id = new.restaurant_id
  for update;

  if v_branch_id is null then
    raise exception 'Cashier branch does not belong to restaurant';
  end if;

  select count(*)
    into v_count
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

drop trigger if exists cashier_accounts_limit_before_write on public.cashier_accounts;
create trigger cashier_accounts_limit_before_write
before insert or update of restaurant_id, branch_id on public.cashier_accounts
for each row execute function public.enforce_cashier_account_limit();

commit;
