-- Customer ordering foundation for Pager
-- This file is a migration only. It is NOT applied to Supabase automatically.
-- Review and apply it deliberately in the intended Supabase project.

begin;

alter table public.orders
  add column if not exists total_amount numeric(12,2) not null default 0;

-- The prior read-only audit found no duplicate numbers per branch.
create unique index if not exists orders_branch_number_key
  on public.orders(branch_id, number);

create table if not exists public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  menu_item_id uuid references public.menu_items(id) on delete set null,
  item_name text not null,
  unit_price numeric(12,2) not null check (unit_price >= 0),
  quantity integer not null check (quantity between 1 and 99),
  line_total numeric(12,2) not null check (line_total >= 0),
  created_at timestamptz not null default now()
);

create index if not exists order_items_order_id_idx
  on public.order_items(order_id);

create table if not exists public.subscriptions (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  plan_name text not null,
  amount numeric(12,2) not null default 0 check (amount >= 0),
  status text not null default 'trial'
    check (status in ('active', 'trial', 'expired', 'cancelled')),
  created_at timestamptz not null default now()
);

create index if not exists subscriptions_restaurant_id_idx
  on public.subscriptions(restaurant_id);

alter table public.subscriptions enable row level security;

drop policy if exists subscriptions_platform_admin on public.subscriptions;
create policy subscriptions_platform_admin
on public.subscriptions
for all
to authenticated
using (public.is_platform_admin())
with check (public.is_platform_admin());

grant select, insert, update, delete on public.subscriptions to authenticated;


alter table public.order_items enable row level security;

drop policy if exists order_items_staff_read on public.order_items;
create policy order_items_staff_read
on public.order_items
for select
to authenticated
using (
  exists (
    select 1
    from public.orders o
    join public.staff s on s.restaurant_id = o.restaurant_id
    where o.id = order_items.order_id
      and s.user_id = auth.uid()
  )
  or public.is_platform_admin()
);

-- RLS policies do not grant SQL table privileges by themselves.
-- This grant allows signed-in staff to read order lines, subject to the policy above.
grant select on public.order_items to authenticated;

create or replace function public.public_menu_by_slug(p_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_result jsonb;
begin
  if p_slug is null or btrim(p_slug) = '' then
    return null;
  end if;

  select r.id
    into v_restaurant_id
  from public.restaurants r
  where r.slug = p_slug
  limit 1;

  if v_restaurant_id is null then
    return null;
  end if;

  select jsonb_build_object(
    'restaurant', (
      select jsonb_build_object('id', r.id, 'name', r.name, 'slug', r.slug)
      from public.restaurants r
      where r.id = v_restaurant_id
    ),
    'branches', coalesce((
      select jsonb_agg(
        jsonb_build_object('id', b.id, 'name', b.name)
        order by b.created_at, b.name
      )
      from public.branches b
      where b.restaurant_id = v_restaurant_id
    ), '[]'::jsonb),
    'categories', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'id', c.id,
          'name', c.name,
          'sort_order', c.sort_order,
          'items', coalesce((
            select jsonb_agg(
              jsonb_build_object(
                'id', i.id,
                'name', i.name,
                'description', i.description,
                'price', i.price,
                'image_url', i.image_url
              )
              order by i.sort_order, i.name
            )
            from public.menu_items i
            where i.category_id = c.id
              and i.restaurant_id = v_restaurant_id
              and i.is_available = true
          ), '[]'::jsonb)
        )
        order by c.sort_order, c.name
      )
      from public.menu_categories c
      where c.restaurant_id = v_restaurant_id
        and c.is_active = true
    ), '[]'::jsonb)
  )
  into v_result;

  return v_result;
end;
$$;

create or replace function public.create_customer_order(
  p_slug text,
  p_branch_id uuid,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_order_id uuid;
  v_token uuid;
  v_number integer;
  v_line jsonb;
  v_item_id uuid;
  v_quantity integer;
  v_name text;
  v_price numeric(12,2);
  v_line_total numeric(12,2);
  v_total numeric(12,2) := 0;
begin
  if p_slug is null or btrim(p_slug) = '' then
    raise exception 'Restaurant slug is required';
  end if;

  if p_branch_id is null then
    raise exception 'Branch is required';
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 then
    raise exception 'The order must contain at least one item';
  end if;

  if jsonb_array_length(p_items) > 40 then
    raise exception 'An order cannot contain more than 40 item lines';
  end if;

  select r.id
    into v_restaurant_id
  from public.restaurants r
  where r.slug = p_slug
  limit 1;

  if v_restaurant_id is null then
    raise exception 'Restaurant not found';
  end if;

  perform 1
  from public.branches b
  where b.id = p_branch_id
    and b.restaurant_id = v_restaurant_id
  for update;

  if not found then
    raise exception 'Branch does not belong to this restaurant';
  end if;

  -- Serialize order-number allocation for this branch.
  perform pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 0));

  select coalesce(max(o.number), 0) + 1
    into v_number
  from public.orders o
  where o.branch_id = p_branch_id;

  insert into public.orders (
    restaurant_id, branch_id, number, status, total_amount
  )
  values (
    v_restaurant_id, p_branch_id, v_number, 'preparing', 0
  )
  returning id, token into v_order_id, v_token;

  for v_line in
    select value from jsonb_array_elements(p_items)
  loop
    if jsonb_typeof(v_line) <> 'object' then
      raise exception 'Each order line must be an object';
    end if;

    begin
      v_item_id := (v_line->>'id')::uuid;
      v_quantity := (v_line->>'quantity')::integer;
    exception when others then
      raise exception 'Invalid item or quantity in order';
    end;

    if v_item_id is null or v_quantity is null
       or v_quantity < 1 or v_quantity > 99 then
      raise exception 'Quantity must be between 1 and 99';
    end if;

    select i.name, i.price
      into v_name, v_price
    from public.menu_items i
    join public.menu_categories c
      on c.id = i.category_id
     and c.restaurant_id = i.restaurant_id
    where i.id = v_item_id
      and i.restaurant_id = v_restaurant_id
      and i.is_available = true
      and c.is_active = true;

    if not found then
      raise exception 'An item is unavailable or does not belong to this restaurant';
    end if;

    if v_price is null or v_price < 0 then
      raise exception 'Invalid menu item price';
    end if;

    v_line_total := v_price * v_quantity;
    v_total := v_total + v_line_total;

    insert into public.order_items (
      order_id, menu_item_id, item_name, unit_price, quantity, line_total
    )
    values (
      v_order_id, v_item_id, v_name, v_price, v_quantity, v_line_total
    );
  end loop;

  update public.orders
  set total_amount = v_total
  where id = v_order_id;

  return jsonb_build_object(
    'order_id', v_order_id,
    'number', v_number,
    'token', v_token,
    'total_amount', v_total,
    'status', 'preparing'
  );
end;
$$;



-- Public customer tracking exposes only the order number and status by secret token.
create or replace function public.order_status_by_token(t uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'number', o.number,
    'status', o.status
  )
  from public.orders o
  where o.token = t
  limit 1;
$$;

revoke all on function public.public_menu_by_slug(text) from public;
grant execute on function public.public_menu_by_slug(text) to anon, authenticated;

revoke all on function public.create_customer_order(text, uuid, jsonb) from public;
grant execute on function public.create_customer_order(text, uuid, jsonb) to anon, authenticated;

revoke all on function public.order_status_by_token(uuid) from public;
grant execute on function public.order_status_by_token(uuid) to anon, authenticated;


-- Public display bucket for restaurant menu photos.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'menu-images',
  'menu-images',
  true,
  5242880,
  array['image/jpeg', 'image/png', 'image/webp']
)
on conflict (id) do update
set public = true,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists menu_images_staff_upload on storage.objects;
create policy menu_images_staff_upload
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'menu-images'
  and (storage.foldername(name))[1] in (
    select mr.restaurant_id::text from public.my_restaurants() as mr(restaurant_id)
  )
);

drop policy if exists menu_images_staff_update on storage.objects;
create policy menu_images_staff_update
on storage.objects
for update
to authenticated
using (
  bucket_id = 'menu-images'
  and (storage.foldername(name))[1] in (
    select mr.restaurant_id::text from public.my_restaurants() as mr(restaurant_id)
  )
)
with check (
  bucket_id = 'menu-images'
  and (storage.foldername(name))[1] in (
    select mr.restaurant_id::text from public.my_restaurants() as mr(restaurant_id)
  )
);

drop policy if exists menu_images_staff_delete on storage.objects;
create policy menu_images_staff_delete
on storage.objects
for delete
to authenticated
using (
  bucket_id = 'menu-images'
  and (storage.foldername(name))[1] in (
    select mr.restaurant_id::text from public.my_restaurants() as mr(restaurant_id)
  )
);


commit;
