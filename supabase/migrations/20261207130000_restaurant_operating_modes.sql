-- Pager: restaurant operating modes and cashier-only POS invoice orders
-- Safe additive migration. Existing restaurants default to online + cashier.
begin;

alter table public.restaurants
  add column if not exists system_mode text not null default 'online_cashier';

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.restaurants'::regclass
      and conname = 'restaurants_system_mode_check'
  ) then
    alter table public.restaurants
      add constraint restaurants_system_mode_check
      check (system_mode in ('online_cashier', 'cashier_only'));
  end if;
end;
$$;

-- Public menu RPC returns the restaurant mode. Cashier-only restaurants
-- deliberately receive no branches or menu items through this public endpoint.
create or replace function public.public_menu_by_slug(p_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_restaurant_id uuid;
  v_restaurant_name text;
  v_restaurant_slug text;
  v_system_mode text;
  v_result jsonb;
begin
  if p_slug is null or btrim(p_slug) = '' then
    return null;
  end if;

  select r.id, r.name, r.slug, r.system_mode
    into v_restaurant_id, v_restaurant_name, v_restaurant_slug, v_system_mode
  from public.restaurants r
  where r.slug = p_slug
  limit 1;

  if v_restaurant_id is null then
    return null;
  end if;

  if v_system_mode = 'cashier_only' then
    return jsonb_build_object(
      'restaurant', jsonb_build_object(
        'id', v_restaurant_id,
        'name', v_restaurant_name,
        'slug', v_restaurant_slug
      ),
      'system_mode', v_system_mode,
      'branches', '[]'::jsonb,
      'categories', '[]'::jsonb
    );
  end if;

  select jsonb_build_object(
    'restaurant', jsonb_build_object(
      'id', v_restaurant_id,
      'name', v_restaurant_name,
      'slug', v_restaurant_slug
    ),
    'system_mode', v_system_mode,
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

revoke all on function public.public_menu_by_slug(text) from public;
grant execute on function public.public_menu_by_slug(text) to anon, authenticated;

-- Only a signed-in member of the selected restaurant can create a POS-only order.
-- Invoice number is mandatory; order number is daily and scoped to the branch.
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
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  v_invoice_number := nullif(btrim(p_invoice_number), '');
  if v_invoice_number is null then
    raise exception 'Invoice number is required';
  end if;
  if length(v_invoice_number) > 80 then
    raise exception 'Invoice number cannot exceed 80 characters';
  end if;

  if p_branch_id is null then
    raise exception 'Branch is required';
  end if;

  select b.restaurant_id, r.system_mode
    into v_restaurant_id, v_system_mode
  from public.branches b
  join public.restaurants r on r.id = b.restaurant_id
  where b.id = p_branch_id
  for update of b;

  if v_restaurant_id is null then
    raise exception 'Branch not found';
  end if;

  if v_system_mode <> 'cashier_only' then
    raise exception 'This restaurant is not configured for cashier-only orders';
  end if;

  if not exists (
    select 1
    from public.staff s
    where s.restaurant_id = v_restaurant_id
      and s.user_id = auth.uid()
  ) then
    raise exception 'You are not a member of this restaurant';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 0));

  v_order_day := (now() at time zone 'Asia/Riyadh')::date;

  select coalesce(max(o.number), 0) + 1
    into v_number
  from public.orders o
  where o.branch_id = p_branch_id
    and o.order_day = v_order_day;

  insert into public.orders (
    restaurant_id,
    branch_id,
    number,
    order_day,
    invoice_number,
    status,
    total_amount
  )
  values (
    v_restaurant_id,
    p_branch_id,
    v_number,
    v_order_day,
    v_invoice_number,
    'preparing',
    0
  )
  returning id, token into v_order_id, v_token;

  return jsonb_build_object(
    'order_id', v_order_id,
    'number', v_number,
    'token', v_token,
    'invoice_number', v_invoice_number,
    'status', 'preparing'
  );
end;
$$;

revoke all on function public.create_cashier_only_order(uuid, text) from public;
grant execute on function public.create_cashier_only_order(uuid, text) to authenticated;

commit;
