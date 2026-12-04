-- Each cashier account may belong to only one restaurant.
-- Existing memberships were audited before adding this index.
CREATE UNIQUE INDEX IF NOT EXISTS staff_one_cashier_restaurant_per_user
ON public.staff (user_id)
WHERE role = 'cashier';
