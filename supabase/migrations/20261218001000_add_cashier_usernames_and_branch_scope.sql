-- Cashier accounts managed only by Raneen platform administrators.
-- Existing cashier accounts remain valid; branch_id/username are nullable for legacy rows.
BEGIN;

ALTER TABLE public.staff
  ADD COLUMN IF NOT EXISTS username text,
  ADD COLUMN IF NOT EXISTS branch_id uuid;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'staff_branch_id_fkey'
      AND conrelid = 'public.staff'::regclass
  ) THEN
    ALTER TABLE public.staff
      ADD CONSTRAINT staff_branch_id_fkey
      FOREIGN KEY (branch_id) REFERENCES public.branches(id)
      ON DELETE SET NULL;
  END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS staff_username_lower_unique
  ON public.staff (lower(username))
  WHERE username IS NOT NULL;

ALTER TABLE public.staff
  DROP CONSTRAINT IF EXISTS staff_username_format_check;

ALTER TABLE public.staff
  ADD CONSTRAINT staff_username_format_check
  CHECK (
    username IS NULL
    OR (role = 'cashier' AND username ~ '^[a-z0-9._-]{3,32}$')
  );

CREATE OR REPLACE FUNCTION public.staff_validate_cashier_branch()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NEW.role = 'cashier' AND NEW.branch_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1
      FROM public.branches b
      WHERE b.id = NEW.branch_id
        AND b.restaurant_id = NEW.restaurant_id
    ) THEN
      RAISE EXCEPTION 'Cashier branch must belong to the selected restaurant';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS staff_validate_cashier_branch_trigger ON public.staff;
CREATE TRIGGER staff_validate_cashier_branch_trigger
BEFORE INSERT OR UPDATE OF role, restaurant_id, branch_id
ON public.staff
FOR EACH ROW
EXECUTE FUNCTION public.staff_validate_cashier_branch();

COMMIT;
