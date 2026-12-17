-- Add the management mode flag expected by the platform and owner dashboards.
-- Existing restaurants default to platform-managed until the platform explicitly enables self-service.
alter table public.restaurants
  add column if not exists management_mode text not null default 'managed_by_raneen';

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conrelid = 'public.restaurants'::regclass
      and conname = 'restaurants_management_mode_check'
  ) then
    alter table public.restaurants
      add constraint restaurants_management_mode_check
      check (management_mode in ('managed_by_raneen', 'self_service'));
  end if;
end
$$;

-- Enforce platform-managed owner mode for the Google review URL RPC.
-- Existing RLS policies already gate owner/manager writes on management_mode='self_service'.
-- This closes the SECURITY DEFINER RPC exception when the platform manages the restaurant.

create or replace function public.owner_update_google_review_url(
  p_restaurant_id uuid,
  p_url text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  if p_url is not null and (
    length(p_url) > 2048
    or p_url !~ '^https://[^[:space:]]+$'
  ) then
    raise exception 'A valid HTTPS review URL is required';
  end if;

  if not exists (
    select 1
    from public.staff s
    join public.restaurants r on r.id = s.restaurant_id
    where s.user_id = auth.uid()
      and s.restaurant_id = p_restaurant_id
      and s.role = 'owner'
      and r.management_mode = 'self_service'
  ) then
    raise exception 'Not authorized to update this restaurant';
  end if;

  update public.restaurants
  set google_review_url = p_url
  where id = p_restaurant_id;
end;
$$;

revoke all on function public.owner_update_google_review_url(uuid, text)
from public, anon, authenticated;

grant execute on function public.owner_update_google_review_url(uuid, text)
to authenticated;
