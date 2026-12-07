-- Restrict cashier-only POS order creation to staff with the cashier role.
-- Safe: updates only the function definition; no rows or existing orders are changed.
DO $migration$
DECLARE
  v_definition text;
  v_old text := 'and s.user_id = auth.uid()';
  v_new text := 'and s.user_id = auth.uid() and s.role = ''cashier''';
BEGIN
  SELECT pg_get_functiondef(
    'public.create_cashier_only_order(uuid,text)'::regprocedure
  )
  INTO v_definition;

  IF position(v_old IN v_definition) = 0 THEN
    RAISE EXCEPTION 'Expected membership check was not found; no changes made';
  END IF;

  v_definition := replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END
$migration$;
