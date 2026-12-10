-- Raneen cashier usernames: globally unique and max two per restaurant.
-- Staged only. Do not apply to the production Supabase project until explicitly approved.

begin;

create table if not exists public.cashier_accounts (
  id uuid primary key default gen_random_uuid(),
  username text not null,
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  user_id uuid not null unique references auth.users(id) on delete cascade,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint cashier_accounts_username_format
    check (username = lower(username) and username ~ '^[a-z0-9._-]{3,24}$')
);

create unique index if not exists cashier_accounts_username_global_uidx
  on public.cashier_accounts (lower(username));

create index if not exists cashier_accounts_restaurant_idx
  on public.cashier_accounts (restaurant_id);

alter table public.cashier_accounts enable row level security;

-- The legacy staff index allowed only one cashier role per restaurant.
-- Cashier usernames are now limited by cashier_accounts (maximum two),
-- so remove that conflicting legacy restriction in this staging migration.
drop index if exists public.staff_one_cashier_per_restaurant;

create or replace function public.enforce_cashier_account_limit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_count integer;
begin
  select r.id
    into v_restaurant_id
  from public.restaurants r
  where r.id = new.restaurant_id
  for update;

  if v_restaurant_id is null then
    raise exception 'Restaurant not found';
  end if;

  select count(*)
    into v_count
  from public.cashier_accounts ca
  where ca.restaurant_id = new.restaurant_id
    and (tg_op <> 'UPDATE' or ca.id <> new.id);

  if v_count >= 2 then
    raise exception 'A restaurant can have at most two cashier accounts';
  end if;

  return new;
end;
$$;

drop trigger if exists cashier_accounts_limit_before_write on public.cashier_accounts;
create trigger cashier_accounts_limit_before_write
before insert or update of restaurant_id on public.cashier_accounts
for each row execute function public.enforce_cashier_account_limit();

revoke all on public.cashier_accounts from anon, authenticated;
revoke all on function public.enforce_cashier_account_limit() from public, anon, authenticated;

commit;
