-- Raneen: choose who manages each restaurant.
-- Existing restaurants remain self-managed; no existing records are modified beyond the safe default.
ALTER TABLE public.restaurants
  ADD COLUMN IF NOT EXISTS management_mode text NOT NULL DEFAULT 'self_service';

ALTER TABLE public.restaurants
  DROP CONSTRAINT IF EXISTS restaurants_management_mode_check;

ALTER TABLE public.restaurants
  ADD CONSTRAINT restaurants_management_mode_check
  CHECK (management_mode IN ('self_service', 'managed_by_raneen'));
