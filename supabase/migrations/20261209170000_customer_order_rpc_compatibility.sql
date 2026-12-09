-- Raneen staging: customer online order RPC compatibility and tracking helpers.
-- Additive only. Preserves cashier-only order flow and existing records.

begin;

create or replace function public.create_customer_order(
  p_slug text,
  p_branch_id uuid,
  p_items jsonb,
  p_table_number text,
  p_customer_phone text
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
  v_line jsonb;
  v_item_id uuid;
  v_quantity integer;
  v_name text;
  v_price numeric(12,2);
  v_line_total numeric(12,2);
  v_total numeric(12,2) := 0;
  v_table_number text;
  v_customer_phone text;
begin
  if p_slug is null or btrim(p_slug) = '' then
    raise exception 'Restaurant slug is required';
  end if;
  if p_branch_id is null then
    raise exception 'Branch is required';
  end if;
  if p_items is null
     or jsonb_typeof(p_items) is distinct from 'array'
     or jsonb_array_length(p_items) = 0 then
    raise exception 'The order must contain at least one item';
  end if;
  if jsonb_array_length(p_items) > 40 then
    raise exception 'An order cannot contain more than 40 item lines';
  end if;

  v_table_number := nullif(btrim(coalesce(p_table_number, '')), '');
  v_customer_phone := nullif(btrim(coalesce(p_customer_phone, '')), '');
  if length(coalesce(v_table_number, '')) > 80 then
    raise exception 'Table number cannot exceed 80 characters';
  end if;
  if length(coalesce(v_customer_phone, '')) > 20 then
    raise exception 'Customer phone cannot exceed 20 characters';
  end if;

  select r.id, r.system_mode
    into v_restaurant_id, v_system_mode
  from public.restaurants r
  where r.slug = p_slug
  limit 1;

  if v_restaurant_id is null then
    raise exception 'Restaurant not found';
  end if;
  if v_system_mode = 'cashier_only' then
    raise exception 'Online ordering is disabled for this restaurant';
  end if;

  perform 1
  from public.branches b
  where b.id = p_branch_id
    and b.restaurant_id = v_restaurant_id
  for update;

  if not found then
    raise exception 'Branch does not belong to this restaurant';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 0));
  v_order_day := (now() at time zone 'Asia/Riyadh')::date;

  select coalesce(max(o.number), 0) + 1
    into v_number
  from public.orders o
  where o.branch_id = p_branch_id
    and o.order_day = v_order_day;

  insert into public.orders (
    restaurant_id, branch_id, number, order_day, status,
    total_amount, table_number, customer_phone
  )
  values (
    v_restaurant_id, p_branch_id, v_number, v_order_day, 'preparing',
    0, v_table_number, v_customer_phone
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
      order_id, menu_item_id, item_name, quantity, unit_price, line_total
    )
    values (
      v_order_id, v_item_id, v_name, v_quantity, v_price, v_line_total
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

create or replace function public.customer_invoice_status_by_token(t uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'number', o.number,
    'status', o.status,
    'invoice_number', coalesce(nullif(o.invoice_number, ''), o.number::text)
  )
  from public.orders o
  where o.token = t
  limit 1;
$$;

create or replace function public.customer_google_review_url_by_token(t uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select r.google_review_url
  from public.orders o
  join public.restaurants r on r.id = o.restaurant_id
  where o.token = t
  limit 1;
$$;

revoke all on function public.create_customer_order(text, uuid, jsonb, text, text) from public;
grant execute on function public.create_customer_order(text, uuid, jsonb, text, text) to anon, authenticated;

revoke all on function public.customer_invoice_status_by_token(uuid) from public;
grant execute on function public.customer_invoice_status_by_token(uuid) to anon, authenticated;

revoke all on function public.customer_google_review_url_by_token(uuid) from public;
grant execute on function public.customer_google_review_url_by_token(uuid) to anon, authenticated;

commit;
