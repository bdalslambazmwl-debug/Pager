-- Raneen: independent subscription records for each restaurant branch.
-- Additive migration: preserves legacy restaurant-level subscriptions and all payment rows.
begin;

alter table public.subscriptions
  add column if not exists branch_id uuid references public.branches(id) on delete restrict,
  add column if not exists starts_at timestamptz,
  add column if not exists ends_at timestamptz;

create index if not exists subscriptions_branch_id_idx
  on public.subscriptions(branch_id);

-- Copy the latest legacy subscription to each branch that has no branch subscription.
-- Legacy rows (branch_id IS NULL) and their payment history are deliberately retained.
do $$
declare
  v_branch record;
  v_legacy record;
begin
  for v_branch in
    select b.id, b.restaurant_id
    from public.branches b
    where not exists (
      select 1 from public.subscriptions s where s.branch_id = b.id
    )
  loop
    select s.plan_name, s.amount, s.status, s.starts_at, s.ends_at
      into v_legacy
    from public.subscriptions s
    where s.restaurant_id = v_branch.restaurant_id
      and s.branch_id is null
    order by s.created_at desc, s.id desc
    limit 1;

    if found then
      insert into public.subscriptions
        (restaurant_id, branch_id, plan_name, amount, status, starts_at, ends_at)
      values
        (v_branch.restaurant_id, v_branch.id, v_legacy.plan_name,
         v_legacy.amount, v_legacy.status, v_legacy.starts_at, v_legacy.ends_at);
    end if;
  end loop;
end;
$$;

-- Used by the app to determine whether a particular branch is currently subscribed.
create or replace function public.branch_subscription_is_active(p_branch_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.subscriptions s
    where s.branch_id = p_branch_id
      and s.status in ('active', 'trial')
      and (s.starts_at is null or s.starts_at <= now())
      and (s.ends_at is null or s.ends_at >= now())
  );
$$;

revoke all on function public.branch_subscription_is_active(uuid) from public;
grant execute on function public.branch_subscription_is_active(uuid) to anon, authenticated;

commit;
