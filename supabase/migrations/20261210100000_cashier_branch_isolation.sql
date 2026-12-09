-- Assign each cashier to exactly one branch and enforce it in database access paths.
-- Existing cashier accounts remain intact with a NULL branch until their owner assigns one.
begin;

create unique index if not exists branches_id_restaurant_uidx
  on public.branches(id, restaurant_id);

alter table public.staff add column if not exists branch_id uuid;
alter table public.cashier_accounts add column if not exists branch_id uuid;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'staff_branch_restaurant_fkey') then
    alter table public.staff
      add constraint staff_branch_restaurant_fkey
      foreign key (branch_id, restaurant_id)
      references public.branches(id, restaurant_id)
      on delete set null (branch_id);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'cashier_accounts_branch_restaurant_fkey') then
    alter table public.cashier_accounts
      add constraint cashier_accounts_branch_restaurant_fkey
      foreign key (branch_id, restaurant_id)
      references public.branches(id, restaurant_id)
      on delete set null (branch_id);
  end if;
end $$;

create index if not exists staff_restaurant_branch_idx
  on public.staff(restaurant_id, branch_id);

drop policy if exists branches_staff_read on public.branches;
create policy branches_staff_read
on public.branches for select to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = branches.restaurant_id
    and (
      s.role in ('owner', 'manager')
      or (s.role = 'cashier' and s.branch_id = branches.id)
    )
));

drop policy if exists orders_staff_read on public.orders;
create policy orders_staff_read
on public.orders for select to authenticated
using (exists (
  select 1 from public.staff s
  where s.user_id = auth.uid()
    and s.restaurant_id = orders.restaurant_id
    and (
      s.role in ('owner', 'manager')
      or (s.role = 'cashier' and s.branch_id = orders.branch_id)
    )
));

create or replace function public.create_cashier_only_order(
  p_branch_id uuid,
  p_invoice_number text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_system_mode text;
  v_order_id uuid;
  v_token uuid;
  v_order_day date;
  v_number integer;
  v_invoice_number text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  v_invoice_number := nullif(btrim(p_invoice_number), '');
  if v_invoice_number is null then raise exception 'Invoice number is required'; end if;
  if length(v_invoice_number) > 80 then raise exception 'Invoice number cannot exceed 80 characters'; end if;
  if p_branch_id is null then raise exception 'Branch is required'; end if;

  select b.restaurant_id, r.system_mode
    into v_restaurant_id, v_system_mode
  from public.branches b
  join public.restaurants r on r.id = b.restaurant_id
  where b.id = p_branch_id
  for update of b;

  if v_restaurant_id is null then raise exception 'Branch not found'; end if;
  if v_system_mode <> 'cashier_only' then
    raise exception 'This restaurant is not configured for cashier-only orders';
  end if;
  if not exists (
    select 1 from public.staff s
    where s.restaurant_id = v_restaurant_id
      and s.user_id = auth.uid()
      and s.role = 'cashier'
      and s.branch_id = p_branch_id
  ) then
    raise exception 'Cashier is not assigned to this branch';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 0));
  v_order_day := (now() at time zone 'Asia/Riyadh')::date;
  select coalesce(max(o.number), 0) + 1 into v_number
  from public.orders o
  where o.branch_id = p_branch_id and o.order_day = v_order_day;

  insert into public.orders (
    restaurant_id, branch_id, number, order_day, invoice_number, status, total_amount
  ) values (
    v_restaurant_id, p_branch_id, v_number, v_order_day, v_invoice_number, 'preparing', 0
  ) returning id, token into v_order_id, v_token;

  return jsonb_build_object(
    'order_id', v_order_id, 'number', v_number, 'token', v_token,
    'invoice_number', v_invoice_number, 'status', 'preparing'
  );
end;
$$;

revoke all on function public.create_cashier_only_order(uuid, text) from public;
grant execute on function public.create_cashier_only_order(uuid, text) to authenticated;

create or replace function public.update_cashier_order(
  p_order_id uuid,
  p_status text default null,
  p_invoice_number text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_restaurant_id uuid;
  v_branch_id uuid;
  v_current_status text;
  v_invoice_number text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if p_order_id is null then raise exception 'Order is required'; end if;
  if p_status is not null and p_status not in ('ready', 'collected') then
    raise exception 'Invalid cashier status';
  end if;
  if p_invoice_number is not null then
    v_invoice_number := nullif(btrim(p_invoice_number), '');
    if v_invoice_number is null then raise exception 'Invoice number cannot be empty'; end if;
    if length(v_invoice_number) > 80 then raise exception 'Invoice number cannot exceed 80 characters'; end if;
  end if;
  if p_status is null and v_invoice_number is null then raise exception 'No update supplied'; end if;

  select o.restaurant_id, o.branch_id, o.status
    into v_restaurant_id, v_branch_id, v_current_status
  from public.orders o
  where o.id = p_order_id
  for update;

  if v_restaurant_id is null then raise exception 'Order not found'; end if;
  if not exists (
    select 1 from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = v_restaurant_id
      and s.role = 'cashier'
      and s.branch_id = v_branch_id
  ) then
    raise exception 'Cashier is not assigned to this order branch';
  end if;
  if p_status = 'ready' and v_current_status <> 'preparing' then
    raise exception 'Only preparing orders can be marked ready';
  end if;
  if p_status = 'collected' and v_current_status <> 'ready' then
    raise exception 'Only ready orders can be marked collected';
  end if;

  update public.orders
  set invoice_number = coalesce(v_invoice_number, invoice_number),
      status = coalesce(p_status, status),
      ready_at = case when p_status = 'ready' then now() else ready_at end
  where id = p_order_id;

  return jsonb_build_object(
    'order_id', p_order_id,
    'status', coalesce(p_status, v_current_status),
    'updated', true
  );
end;
$function$;

revoke all on function public.update_cashier_order(uuid, text, text) from public;
grant execute on function public.update_cashier_order(uuid, text, text) to authenticated;

commit;
