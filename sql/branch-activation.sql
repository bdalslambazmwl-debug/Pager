-- Raneen branch activation enforcement
-- Safe with existing order history: no orders, order_items, or branches are deleted.

CREATE OR REPLACE FUNCTION public.public_menu_by_slug(p_slug text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_restaurant_id uuid;
  v_restaurant_name text;
  v_restaurant_slug text;
  v_system_mode text;
  v_result jsonb;
BEGIN
  IF p_slug IS NULL OR btrim(p_slug) = '' THEN
    RETURN NULL;
  END IF;

  SELECT r.id, r.name, r.slug, r.system_mode
  INTO v_restaurant_id, v_restaurant_name, v_restaurant_slug, v_system_mode
  FROM public.restaurants r
  WHERE r.slug = p_slug
  LIMIT 1;

  IF v_restaurant_id IS NULL THEN
    RETURN NULL;
  END IF;

  IF v_system_mode = 'cashier_only' THEN
    RETURN jsonb_build_object(
      'restaurant', jsonb_build_object('id', v_restaurant_id, 'name', v_restaurant_name, 'slug', v_restaurant_slug),
      'system_mode', v_system_mode,
      'branches', '[]'::jsonb,
      'categories', '[]'::jsonb
    );
  END IF;

  SELECT jsonb_build_object(
    'restaurant', jsonb_build_object('id', v_restaurant_id, 'name', v_restaurant_name, 'slug', v_restaurant_slug),
    'system_mode', v_system_mode,
    'branches', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object('id', b.id, 'name', b.name)
        ORDER BY b.created_at, b.name
      )
      FROM public.branches b
      WHERE b.restaurant_id = v_restaurant_id
        AND b.is_active = true
    ), '[]'::jsonb),
    'categories', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'id', c.id,
          'name', c.name,
          'sort_order', c.sort_order,
          'items', COALESCE((
            SELECT jsonb_agg(
              jsonb_build_object(
                'id', i.id,
                'name', i.name,
                'description', i.description,
                'price', i.price,
                'image_url', i.image_url
              )
              ORDER BY i.sort_order, i.name
            )
            FROM public.menu_items i
            WHERE i.category_id = c.id
              AND i.restaurant_id = v_restaurant_id
              AND i.is_available = true
          ), '[]'::jsonb)
        )
        ORDER BY c.sort_order, c.name
      )
      FROM public.menu_categories c
      WHERE c.restaurant_id = v_restaurant_id
        AND c.is_active = true
    ), '[]'::jsonb)
  )
  INTO v_result;

  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_customer_order(
  p_slug text,
  p_branch_id uuid,
  p_items jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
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
  v_order_day date := (now() AT TIME ZONE 'Asia/Riyadh')::date;
BEGIN
  IF p_slug IS NULL OR btrim(p_slug) = '' THEN
    RAISE EXCEPTION 'Restaurant slug is required';
  END IF;
  IF p_branch_id IS NULL THEN
    RAISE EXCEPTION 'Branch is required';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
     OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'The order must contain at least one item';
  END IF;
  IF jsonb_array_length(p_items) > 40 THEN
    RAISE EXCEPTION 'An order cannot contain more than 40 item lines';
  END IF;

  SELECT r.id INTO v_restaurant_id
  FROM public.restaurants r
  WHERE r.slug = p_slug
  LIMIT 1;
  IF v_restaurant_id IS NULL THEN
    RAISE EXCEPTION 'Restaurant not found';
  END IF;

  PERFORM 1
  FROM public.branches b
  WHERE b.id = p_branch_id
    AND b.restaurant_id = v_restaurant_id
    AND b.is_active = true
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Branch is inactive or does not belong to this restaurant';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 0));
  SELECT COALESCE(max(o.number), 0) + 1
  INTO v_number
  FROM public.orders o
  WHERE o.branch_id = p_branch_id
    AND o.order_day = v_order_day;

  INSERT INTO public.orders (
    restaurant_id, branch_id, number, order_day, status, total_amount
  )
  VALUES (
    v_restaurant_id, p_branch_id, v_number, v_order_day, 'preparing', 0
  )
  RETURNING id, token INTO v_order_id, v_token;

  FOR v_line IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    IF jsonb_typeof(v_line) <> 'object' THEN
      RAISE EXCEPTION 'Each order line must be an object';
    END IF;
    BEGIN
      v_item_id := (v_line->>'id')::uuid;
      v_quantity := (v_line->>'quantity')::integer;
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION 'Invalid item or quantity in order';
    END;

    IF v_item_id IS NULL OR v_quantity IS NULL OR v_quantity < 1 OR v_quantity > 99 THEN
      RAISE EXCEPTION 'Quantity must be between 1 and 99';
    END IF;

    SELECT i.name, i.price
    INTO v_name, v_price
    FROM public.menu_items i
    JOIN public.menu_categories c
      ON c.id = i.category_id
     AND c.restaurant_id = i.restaurant_id
    WHERE i.id = v_item_id
      AND i.restaurant_id = v_restaurant_id
      AND i.is_available = true
      AND c.is_active = true;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'An item is unavailable or does not belong to this restaurant';
    END IF;
    IF v_price IS NULL OR v_price < 0 THEN
      RAISE EXCEPTION 'Invalid menu item price';
    END IF;

    v_line_total := v_price * v_quantity;
    v_total := v_total + v_line_total;
    INSERT INTO public.order_items (
      order_id, menu_item_id, item_name, unit_price, quantity, line_total
    )
    VALUES (
      v_order_id, v_item_id, v_name, v_price, v_quantity, v_line_total
    );
  END LOOP;

  UPDATE public.orders SET total_amount = v_total WHERE id = v_order_id;
  RETURN jsonb_build_object(
    'order_id', v_order_id,
    'number', v_number,
    'token', v_token,
    'total_amount', v_total,
    'status', 'preparing'
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_cashier_only_order(
  p_branch_id uuid,
  p_invoice_number text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_restaurant_id uuid;
  v_system_mode text;
  v_branch_active boolean;
  v_order_id uuid;
  v_token uuid;
  v_order_day date;
  v_number integer;
  v_invoice_number text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  v_invoice_number := NULLIF(btrim(p_invoice_number), '');
  IF v_invoice_number IS NULL THEN
    RAISE EXCEPTION 'Invoice number is required';
  END IF;
  IF length(v_invoice_number) > 80 THEN
    RAISE EXCEPTION 'Invoice number cannot exceed 80 characters';
  END IF;
  IF p_branch_id IS NULL THEN
    RAISE EXCEPTION 'Branch is required';
  END IF;

  SELECT b.restaurant_id, r.system_mode, b.is_active
  INTO v_restaurant_id, v_system_mode, v_branch_active
  FROM public.branches b
  JOIN public.restaurants r ON r.id = b.restaurant_id
  WHERE b.id = p_branch_id
  FOR UPDATE OF b;

  IF v_restaurant_id IS NULL THEN
    RAISE EXCEPTION 'Branch not found';
  END IF;
  IF v_branch_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'This branch is inactive';
  END IF;
  IF v_system_mode <> 'cashier_only' THEN
    RAISE EXCEPTION 'This restaurant is not configured for cashier-only orders';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.staff s
    WHERE s.restaurant_id = v_restaurant_id
      AND s.user_id = auth.uid()
      AND s.role = 'cashier'
      AND (s.branch_id IS NULL OR s.branch_id = p_branch_id)
  ) THEN
    RAISE EXCEPTION 'You are not a cashier for this branch';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_branch_id::text, 0));
  v_order_day := (now() AT TIME ZONE 'Asia/Riyadh')::date;
  SELECT COALESCE(max(o.number), 0) + 1
  INTO v_number
  FROM public.orders o
  WHERE o.branch_id = p_branch_id
    AND o.order_day = v_order_day;

  INSERT INTO public.orders (
    restaurant_id, branch_id, number, order_day, invoice_number, status, total_amount
  )
  VALUES (
    v_restaurant_id, p_branch_id, v_number, v_order_day, v_invoice_number, 'preparing', 0
  )
  RETURNING id, token INTO v_order_id, v_token;

  RETURN jsonb_build_object(
    'order_id', v_order_id,
    'number', v_number,
    'token', v_token,
    'invoice_number', v_invoice_number,
    'status', 'preparing'
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_cashier_order(
  p_order_id uuid,
  p_status text,
  p_invoice_number text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_restaurant_id uuid;
  v_branch_id uuid;
  v_current_status text;
  v_invoice_number text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT o.restaurant_id, o.branch_id, o.status
  INTO v_restaurant_id, v_branch_id, v_current_status
  FROM public.orders o
  WHERE o.id = p_order_id
  FOR UPDATE;

  IF v_restaurant_id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  PERFORM 1
  FROM public.branches b
  WHERE b.id = v_branch_id
    AND b.is_active = true
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This branch is inactive';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.staff s
    WHERE s.restaurant_id = v_restaurant_id
      AND s.user_id = auth.uid()
      AND s.role = 'cashier'
      AND (s.branch_id IS NULL OR s.branch_id = v_branch_id)
  ) THEN
    RAISE EXCEPTION 'Not authorized for this branch';
  END IF;

  IF p_status IS NULL THEN
    v_invoice_number := NULLIF(BTRIM(p_invoice_number), '');
    IF v_invoice_number IS NULL THEN
      RAISE EXCEPTION 'Invoice number is required';
    END IF;
    IF LENGTH(v_invoice_number) > 80 THEN
      RAISE EXCEPTION 'Invoice number cannot exceed 80 characters';
    END IF;
    UPDATE public.orders
    SET invoice_number = v_invoice_number
    WHERE id = p_order_id;
  ELSIF p_status = 'ready' AND v_current_status = 'preparing' THEN
    UPDATE public.orders
    SET status = 'ready', ready_at = now()
    WHERE id = p_order_id;
  ELSIF p_status = 'collected' AND v_current_status = 'ready' THEN
    UPDATE public.orders
    SET status = 'collected'
    WHERE id = p_order_id;
  ELSE
    RAISE EXCEPTION 'Invalid order status transition';
  END IF;

  RETURN jsonb_build_object('success', true, 'order_id', p_order_id);
END;
$function$;

-- Cashiers can see only active branches assigned to them.
DROP POLICY IF EXISTS branches_staff_read ON public.branches;
CREATE POLICY branches_staff_read ON public.branches
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.staff s
    WHERE s.restaurant_id = branches.restaurant_id
      AND s.user_id = auth.uid()
      AND (
        s.role <> 'cashier'
        OR (
          branches.is_active = true
          AND (s.branch_id IS NULL OR s.branch_id = branches.id)
        )
      )
  )
);

-- Preserve historical orders for owners/managers, but restrict cashier access to active assigned branches.
DROP POLICY IF EXISTS o_all ON public.orders;
CREATE POLICY o_all ON public.orders
FOR ALL TO public
USING (
  restaurant_id IN (SELECT public.my_restaurants())
  AND (
    NOT EXISTS (
      SELECT 1 FROM public.staff s
      WHERE s.restaurant_id = orders.restaurant_id
        AND s.user_id = auth.uid()
        AND s.role = 'cashier'
    )
    OR EXISTS (
      SELECT 1
      FROM public.staff s
      JOIN public.branches b ON b.id = orders.branch_id
      WHERE s.restaurant_id = orders.restaurant_id
        AND s.user_id = auth.uid()
        AND s.role = 'cashier'
        AND b.is_active = true
        AND (s.branch_id IS NULL OR s.branch_id = b.id)
    )
  )
)
WITH CHECK (
  restaurant_id IN (SELECT public.my_restaurants())
  AND (
    NOT EXISTS (
      SELECT 1 FROM public.staff s
      WHERE s.restaurant_id = orders.restaurant_id
        AND s.user_id = auth.uid()
        AND s.role = 'cashier'
    )
    OR EXISTS (
      SELECT 1
      FROM public.staff s
      JOIN public.branches b ON b.id = orders.branch_id
      WHERE s.restaurant_id = orders.restaurant_id
        AND s.user_id = auth.uid()
        AND s.role = 'cashier'
        AND b.is_active = true
        AND (s.branch_id IS NULL OR s.branch_id = b.id)
    )
  )
);

DROP POLICY IF EXISTS staff_read_order_items ON public.order_items;
CREATE POLICY staff_read_order_items ON public.order_items
FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1
    FROM public.orders o
    WHERE o.id = order_items.order_id
      AND (
        o.restaurant_id IN (SELECT public.my_restaurants())
        AND (
          NOT EXISTS (
            SELECT 1 FROM public.staff s
            WHERE s.restaurant_id = o.restaurant_id
              AND s.user_id = auth.uid()
              AND s.role = 'cashier'
          )
          OR EXISTS (
            SELECT 1
            FROM public.staff s
            JOIN public.branches b ON b.id = o.branch_id
            WHERE s.restaurant_id = o.restaurant_id
              AND s.user_id = auth.uid()
              AND s.role = 'cashier'
              AND b.is_active = true
              AND (s.branch_id IS NULL OR s.branch_id = b.id)
          )
        )
      )
      OR public.is_platform_admin()
  )
);
