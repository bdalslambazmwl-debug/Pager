-- Raneen production preparation: cashier branch assignment and account registry.
-- PREPARATION ONLY. Do not run against production without explicit approval.
-- Preserves existing auth.users identities, passwords, orders, and restaurant data.

begin;

alter table public.restaurants
  add column if not exists management_mode text not null default 'self_service';

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.restaurants'::regclass
      and conname = 'restaurants_management_mode_check'
  ) then
    alter table public.restaurants
      add constraint restaurants_management_mode_check
      check (management_mode in ('self_service', 'managed_by_raneen'));
  end if;
end $$;

create unique index if not exists branches_id_restaurant_uidx
  on public.branches(id, restaurant_id);

alter table public.staff
  add column if not exists branch_id uuid;

-- Allow the configured maximum of two cashiers per restaurant branch.
-- The old partial index limited the entire restaurant to one cashier.
drop index if exists public.staff_one_cashier_per_restaurant;

create table if not exists public.cashier_accounts (
  id uuid primary key default gen_random_uuid(),
  username text not null,
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  branch_id uuid not null,
  user_id uuid not null unique references auth.users(id) on delete cascade,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint cashier_accounts_username_format
    check (username = lower(username) and username ~ '^[a-z0-9._-]{3,40}$'),
  constraint cashier_accounts_branch_restaurant_fkey
    foreign key (branch_id, restaurant_id)
    references public.branches(id, restaurant_id)
    on delete restrict
);

create unique index if not exists cashier_accounts_username_uidx
  on public.cashier_accounts(lower(username));

create index if not exists cashier_accounts_branch_idx
  on public.cashier_accounts(restaurant_id, branch_id);

create index if not exists staff_restaurant_branch_idx
  on public.staff(restaurant_id, branch_id);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.staff'::regclass
      and conname = 'staff_branch_restaurant_fkey'
  ) then
    alter table public.staff
      add constraint staff_branch_restaurant_fkey
      foreign key (branch_id, restaurant_id)
      references public.branches(id, restaurant_id)
      on delete set null (branch_id)
      not valid;
  end if;
end $$;

-- Fail safely rather than silently leaving the existing cashier unassigned.
do $$
begin
  if not exists (
    select 1 from public.branches
    where id = '8ee69977-e766-43ac-b156-c963460032cf'::uuid
      and restaurant_id = 'c43c9c83-ffce-4d85-a0ce-d8a040546d60'::uuid
  ) then
    raise exception 'The selected main branch does not belong to the demo restaurant';
  end if;

  if not exists (
    select 1 from public.staff
    where restaurant_id = 'c43c9c83-ffce-4d85-a0ce-d8a040546d60'::uuid
      and user_id = 'ae95ef5c-681a-4a98-a43a-3309b27b0323'::uuid
      and role = 'cashier'
  ) then
    raise exception 'The existing demo cashier staff record was not found; refusing to create an unlinked cashier account';
  end if;
end $$;

-- Assign the existing demo restaurant cashier to the branch explicitly selected
-- by the owner. This does not alter the Supabase Auth identity or password.
update public.staff
set branch_id = '8ee69977-e766-43ac-b156-c963460032cf'::uuid
where restaurant_id = 'c43c9c83-ffce-4d85-a0ce-d8a040546d60'::uuid
  and user_id = 'ae95ef5c-681a-4a98-a43a-3309b27b0323'::uuid
  and role = 'cashier';

-- Preserve the existing cashier login identity. The generated legacy username
-- is an internal unique label only; username login stays disabled until a
-- compatible sign-in transition is reviewed and explicitly enabled.
insert into public.cashier_accounts
  (username, restaurant_id, branch_id, user_id, is_active)
select
  'legacy-' || left(replace(s.user_id::text, '-', ''), 16),
  s.restaurant_id,
  s.branch_id,
  s.user_id,
  true
from public.staff s
where s.restaurant_id = 'c43c9c83-ffce-4d85-a0ce-d8a040546d60'::uuid
  and s.user_id = 'ae95ef5c-681a-4a98-a43a-3309b27b0323'::uuid
  and s.role = 'cashier'
  and s.branch_id = '8ee69977-e766-43ac-b156-c963460032cf'::uuid
on conflict (user_id) do update
set restaurant_id = excluded.restaurant_id,
    branch_id = excluded.branch_id,
    is_active = true;

-- Fail safely if any existing cashier staff record was not explicitly mapped
-- to a branch and represented in the private cashier registry. This prevents
-- the new login flow from silently locking out legacy cashiers after rollout.
do $
begin
  if exists (
    select 1
    from public.staff s
    left join public.cashier_accounts ca
      on ca.user_id = s.user_id
     and ca.restaurant_id = s.restaurant_id
     and ca.branch_id = s.branch_id
    where s.role = 'cashier'
      and (s.branch_id is null or ca.user_id is null)
  ) then
    raise exception 'Migration stopped: one or more existing cashier accounts still need an explicit branch assignment and cashier_accounts record';
  end if;
end $;

alter table public.cashier_accounts enable row level security;
revoke all on public.cashier_accounts from anon, authenticated;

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

drop trigger if exists cashier_accounts_limit_before_write on public.cashier_accounts;
create trigger cashier_accounts_limit_before_write
before insert or update of restaurant_id, branch_id on public.cashier_accounts
for each row execute function public.enforce_cashier_account_limit();

revoke all on function public.enforce_cashier_account_limit() from public, anon, authenticated;

commit;
