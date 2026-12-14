-- Pager staging: trusted cashier assignment RPC.
-- Additive migration: no existing rows are changed.
-- Apply to STAGING only after reviewing the read-only preflight and backup.

begin;

-- Enforce the two-cashier limit even when the trusted Edge Function creates
-- accounts directly with service_role. Locking the branch serializes concurrent
-- inserts and counts inactive accounts as reserved slots.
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

do $$
begin
  if not exists (
    select 1
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'cashier_accounts'
      and t.tgname = 'pager_cashier_account_limit_before_write'
      and not t.tgisinternal
  ) then
    create trigger pager_cashier_account_limit_before_write
    before insert or update of restaurant_id, branch_id
    on public.cashier_accounts
    for each row
    execute function public.pager_enforce_cashier_account_limit();
  end if;
end;
$$;

revoke all on function public.pager_enforce_cashier_account_limit()
  from public, anon, authenticated;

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
begin
  -- Execution is restricted to service_role by the grants below.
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

revoke all on function public.manage_cashier_assignment_v2(uuid, uuid, uuid, boolean)
  from public, anon, authenticated;
grant execute on function public.manage_cashier_assignment_v2(uuid, uuid, uuid, boolean)
  to service_role;

commit;
