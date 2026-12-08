-- Allow restaurant owners to view (but not change) subscriptions for their own restaurant.
-- Price and subscription management remain restricted to platform administrators.
begin;

drop policy if exists "Owners can view their restaurant subscriptions"
  on public.subscriptions;

create policy "Owners can view their restaurant subscriptions"
  on public.subscriptions
  for select
  to authenticated
  using (
    exists (
      select 1
      from public.staff st
      where st.user_id = auth.uid()
        and st.restaurant_id = subscriptions.restaurant_id
        and st.role = 'owner'
    )
  );

commit;
