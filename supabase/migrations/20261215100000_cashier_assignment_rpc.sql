-- Pager staging: trusted cashier assignment RPC.
-- Additive migration: no existing rows are changed.
-- Apply to STAGING only after reviewing the read-only preflight and backup.

begin;

create or replace function public.manage_cashier_assignment(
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
begin
  if auth.uid() is null and current_user <> 'service_role' then
    raise exception 'Trusted service role required';
  end if;
  if p_user_id is null or p_restaurant_id is null or p_active is null then
    raise exception 'Invalid cashier assignment request';
  end if;

  select ca.id
    into v_account_id
  from public.cashier_accounts ca
  where ca.user_id = p_user_id
    and ca.restaurant_id = p_restaurant_id
  for update;

  if v_account_id is null then
    raise exception 'Cashier account not found';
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

revoke all on function public.manage_cashier_assignment(uuid, uuid, uuid, boolean)
  from public, anon, authenticated;
grant execute on function public.manage_cashier_assignment(uuid, uuid, uuid, boolean)
  to service_role;

commit;
