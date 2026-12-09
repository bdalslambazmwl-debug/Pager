-- Raneen staging base schema
-- Schema only: no production data is copied. Apply only to project kzgwggoiymsuyypgpbcf.
begin;

create extension if not exists pgcrypto;

create table if not exists public.restaurants (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  slug text not null unique,
  google_review_url text,
  created_at timestamptz default now()
);

create table if not exists public.branches (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  created_at timestamptz default now()
);

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  phone text,
  created_at timestamptz default now()
);

create table if not exists public.platform_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.staff (
  user_id uuid not null references auth.users(id) on delete cascade,
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  role text not null default 'cashier' check (role in ('owner','manager','cashier')),
  primary key (user_id, restaurant_id)
);

create table if not exists public.menu_categories (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  name text not null,
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.menu_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  category_id uuid references public.menu_categories(id) on delete set null,
  name text not null,
  description text,
  price numeric not null default 0 check (price >= 0),
  image_url text,
  is_available boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  branch_id uuid not null references public.branches(id) on delete cascade,
  number integer not null,
  token uuid not null default gen_random_uuid() unique,
  status text not null default 'preparing'
    check (status in ('preparing','ready','collected','cancelled')),
  total_amount numeric not null default 0,
  table_number text,
  customer_phone text,
  location_note text,
  invoice_number text,
  order_day date,
  ready_at timestamptz,
  push_notified_at timestamptz,
  created_at timestamptz default now()
);

create table if not exists public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  menu_item_id uuid references public.menu_items(id) on delete set null,
  item_name text not null,
  quantity integer not null check (quantity > 0),
  unit_price numeric not null,
  line_total numeric not null,
  created_at timestamptz not null default now()
);

create table if not exists public.subscriptions (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  branch_id uuid references public.branches(id) on delete restrict,
  plan_name text not null default 'شهري',
  amount numeric not null default 0 check (amount >= 0),
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  status text not null default 'active'
    check (status in ('active','expired','cancelled','trial')),
  created_at timestamptz not null default now()
);

create table if not exists public.subscription_payments (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id),
  subscription_id uuid references public.subscriptions(id) on delete set null,
  amount numeric not null default 0 check (amount >= 0),
  payment_date date not null default current_date,
  payment_method text,
  reference_number text,
  notes text,
  status text not null default 'paid'
    check (status in ('paid','pending','refunded','cancelled')),
  created_at timestamptz not null default now()
);

create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  endpoint text not null unique,
  subscription jsonb not null,
  created_at timestamptz not null default now()
);

create table if not exists public.test_connection (
  id bigint primary key,
  message text,
  created_at timestamptz default now()
);

create index if not exists branches_restaurant_id_idx on public.branches(restaurant_id);
create index if not exists menu_categories_restaurant_id_idx on public.menu_categories(restaurant_id);
create index if not exists menu_items_restaurant_id_idx on public.menu_items(restaurant_id);
create index if not exists order_items_order_id_idx on public.order_items(order_id);
create index if not exists subscriptions_restaurant_id_idx on public.subscriptions(restaurant_id);
create index if not exists subscriptions_branch_id_idx on public.subscriptions(branch_id);
create index if not exists subscription_payments_restaurant_idx on public.subscription_payments(restaurant_id);
create index if not exists push_subscriptions_order_id_idx on public.push_subscriptions(order_id);

alter table public.restaurants enable row level security;
alter table public.branches enable row level security;
alter table public.profiles enable row level security;
alter table public.platform_admins enable row level security;
alter table public.staff enable row level security;
alter table public.menu_categories enable row level security;
alter table public.menu_items enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.subscriptions enable row level security;
alter table public.subscription_payments enable row level security;
alter table public.push_subscriptions enable row level security;
alter table public.test_connection enable row level security;

create or replace function public.is_platform_admin()
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.platform_admins pa where pa.user_id = auth.uid()
  );
$$;

create or replace function public.my_restaurants()
returns setof uuid language sql stable security definer set search_path = public
as $$
  select s.restaurant_id from public.staff s where s.user_id = auth.uid();
$$;

revoke all on function public.is_platform_admin() from public;
revoke all on function public.my_restaurants() from public;
grant execute on function public.is_platform_admin() to authenticated;
grant execute on function public.my_restaurants() to authenticated;

create policy restaurants_r_read on public.restaurants for select to public
using (id in (select public.my_restaurants()));
create policy restaurants_platform_admin on public.restaurants for all to authenticated
using (public.is_platform_admin()) with check (public.is_platform_admin());

create policy branches_b_all on public.branches for all to public
using (restaurant_id in (select public.my_restaurants()))
with check (restaurant_id in (select public.my_restaurants()));
create policy branches_platform_admin on public.branches for all to authenticated
using (public.is_platform_admin()) with check (public.is_platform_admin());

create policy categories_restaurant_staff on public.menu_categories for all to public
using (restaurant_id in (select public.my_restaurants()))
with check (restaurant_id in (select public.my_restaurants()));
create policy categories_platform_admin on public.menu_categories for all to authenticated
using (public.is_platform_admin()) with check (public.is_platform_admin());

create policy items_restaurant_staff on public.menu_items for all to public
using (restaurant_id in (select public.my_restaurants()))
with check (restaurant_id in (select public.my_restaurants()));
create policy items_platform_admin on public.menu_items for all to authenticated
using (public.is_platform_admin()) with check (public.is_platform_admin());

create policy orders_o_all on public.orders for all to public
using (restaurant_id in (select public.my_restaurants()))
with check (restaurant_id in (select public.my_restaurants()));
create policy orders_platform_admin on public.orders for all to authenticated
using (public.is_platform_admin()) with check (public.is_platform_admin());

create policy staff_s_read on public.staff for select to public
using (user_id = auth.uid());
create policy staff_platform_admin on public.staff for all to authenticated
using (public.is_platform_admin()) with check (public.is_platform_admin());

create policy platform_admins_self_select on public.platform_admins for select to authenticated
using (user_id = auth.uid());

create policy subscription_payments_platform_admin on public.subscription_payments for all to authenticated
using (public.is_platform_admin()) with check (public.is_platform_admin());

-- Match the audited table ACLs; RLS remains the row-level gate.
grant references, trigger, truncate on public.branches, public.menu_categories,
  public.menu_items, public.order_items, public.orders, public.platform_admins,
  public.profiles, public.restaurants, public.staff, public.subscription_payments,
  public.subscriptions, public.test_connection to anon;
grant select, insert, update, delete, references, trigger, truncate
  on public.branches, public.menu_categories, public.menu_items,
  public.order_items, public.subscription_payments, public.subscriptions
  to authenticated;
grant insert, select, update, references, trigger, truncate on public.orders to authenticated;
grant insert, references, select, trigger, truncate on public.restaurants to authenticated;
grant references, select, trigger, truncate on public.staff to authenticated;
grant references, select, trigger, truncate on public.platform_admins to authenticated;
grant references, trigger, truncate on public.profiles, public.test_connection to authenticated;
grant references, trigger, truncate on public.branches, public.menu_categories,
  public.menu_items, public.order_items, public.platform_admins, public.profiles,
  public.restaurants, public.staff, public.subscription_payments,
  public.subscriptions, public.test_connection to service_role;
grant select, update, references, trigger, truncate on public.orders to service_role;
grant delete, insert, select, update, references, trigger, truncate
  on public.push_subscriptions to service_role;
grant insert, select, update, references on public.staff to service_role;
grant usage, select on all sequences in schema public to authenticated, service_role;

commit;
