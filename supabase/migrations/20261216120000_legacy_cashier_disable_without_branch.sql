-- Pager: safely disable legacy cashier accounts that have not yet been assigned a branch.
-- Additive RPC replacement. Does not assign branches or alter unrelated rows.
-- Apply to STAGING only after read-only preflight and backup review.

begin;

create or replace function public.manage_cashier_assignment_v2(
  p_user_id uuid,
  p_restaurant_id uuid,
  p_branch_id uuid,
  p_active boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account_id uuid;
  v_current_branch_id uuid;
begin
  if p_user_id is null or p_restaurant_id is null or p_active is null then
    raise exception 'Invalid cashier assignment request';
  end if;

  select ca.id, ca.branch_id
    into v_account_id, v_current_branch_id
  from public.cashier_accounts ca
  where ca.user_id = p_user_id
    and ca.restaurant_id = p_restaurant_id
  for update;

  if v_account_id is null then
    raise exception 'Cashier account not found';
  end if;

  -- Legacy account with no branch: allow disabling only.
  -- Update is_active alone so the branch-required trigger is not invoked.
  if v_current_branch_id is null then
    if p_active then
      raise exception 'Cashier branch is required before activation';
    end if;

    if p_branch_id is not null then
      raise exception 'Unassigned cashier cannot be disabled with a branch change';
    end if;

    update public.cashier_accounts
    set is_active = false
    where id = v_account_id;

    delete from public.staff
    where user_id = p_user_id
      and restaurant_id = p_restaurant_id
      and role = 'cashier';

    return;
  end if;

  if p_branch_id is null then
    raise exception 'Cashier branch is required';
  end if;

  if not exists (
    select 1 from public.branches b
    where b.id = p_branch_id
      and b.restaurant_id = p_restaurant_id
  ) then
    raise exception 'Cashier branch does not belong to restaurant';
  end if;

  update public.cashier_accounts
  set branch_id = p_branch_id,
      is_active = p_active
  where id = v_account_id;

  if p_active then
    insert into public.staff(user_id, restaurant_id, branch_id, role)
    values (p_user_id, p_restaurant_id, p_branch_id, 'cashier')
    on conflict (user_id, restaurant_id)
    do update set branch_id = excluded.branch_id, role = 'cashier';
  else
    delete from public.staff
    where user_id = p_user_id
      and restaurant_id = p_restaurant_id
      and role = 'cashier';
  end if;
end;
$$;

revoke all on function public.manage_cashier_assignment_v2(uuid, uuid, uuid, boolean)
  from public, anon, authenticated;
grant execute on function public.manage_cashier_assignment_v2(uuid, uuid, uuid, boolean)
  to service_role;

commit;
