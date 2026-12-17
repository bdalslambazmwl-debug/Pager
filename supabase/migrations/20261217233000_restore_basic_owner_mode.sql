-- Restore the basic owner dashboard behavior after cancelling management-mode controls.
-- Restores the original owner Google review RPC and removes the feature-only column.
BEGIN;

CREATE OR REPLACE FUNCTION public.owner_update_google_review_url(
  p_restaurant_id uuid,
  p_url text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF p_url IS NOT NULL AND (
    length(p_url) > 2048
    OR p_url !~ '^https://[^[:space:]]+$'
  ) THEN
    RAISE EXCEPTION 'A valid HTTPS review URL is required';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.staff s
    WHERE s.user_id = auth.uid()
      AND s.restaurant_id = p_restaurant_id
      AND s.role = 'owner'
  ) THEN
    RAISE EXCEPTION 'Not authorized to update this restaurant';
  END IF;

  UPDATE public.restaurants
  SET google_review_url = p_url
  WHERE id = p_restaurant_id;
END;
$$;

REVOKE ALL ON FUNCTION public.owner_update_google_review_url(uuid, text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.owner_update_google_review_url(uuid, text)
TO authenticated;

ALTER TABLE public.restaurants
  DROP CONSTRAINT IF EXISTS restaurants_management_mode_check;

ALTER TABLE public.restaurants
  DROP COLUMN IF EXISTS management_mode;

COMMIT;
