-- Enforce no more than two cashier accounts assigned to a branch.
-- Legacy cashier rows without a branch remain untouched.
BEGIN;

CREATE OR REPLACE FUNCTION public.staff_enforce_two_cashiers_per_branch()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  cashier_count integer;
BEGIN
  IF NEW.role = 'cashier' AND NEW.branch_id IS NOT NULL THEN
    -- Serialize writes for this branch so concurrent account creation cannot
    -- bypass the two-cashier limit.
    PERFORM pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(NEW.branch_id::text, 0)
    );

    SELECT count(*)
      INTO cashier_count
      FROM public.staff s
     WHERE s.branch_id = NEW.branch_id
       AND s.role = 'cashier'
       AND s.user_id IS DISTINCT FROM NEW.user_id;

    IF cashier_count >= 2 THEN
      RAISE EXCEPTION 'A branch can have at most two cashier accounts'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS staff_enforce_two_cashiers_per_branch_trigger
  ON public.staff;

CREATE TRIGGER staff_enforce_two_cashiers_per_branch_trigger
BEFORE INSERT OR UPDATE OF role, branch_id
ON public.staff
FOR EACH ROW
EXECUTE FUNCTION public.staff_enforce_two_cashiers_per_branch();

COMMIT;
