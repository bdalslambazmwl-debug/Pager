-- Preserve the existing owner/manager review-link permission for self-service restaurants.
-- Additive function definition; no existing data is changed.

create or replace function public.owner_update_google_review_url(
  p_restaurant_id uuid,
  p_google_review_url text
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

  if p_google_review_url is not null and (
    length(p_google_review_url) > 2048
    or p_google_review_url !~ '^https://[^[:space:]]+$'
  ) then
    raise exception 'A valid HTTPS review URL is required';
  end if;

  if not exists (
    select 1
    from public.staff s
    join public.restaurants r on r.id = s.restaurant_id
    where s.user_id = auth.uid()
      and s.restaurant_id = p_restaurant_id
      and s.role in ('owner', 'manager')
      and r.management_mode = 'self_service'
  ) then
    raise exception 'Not authorized to update this restaurant';
  end if;

  update public.restaurants
  set google_review_url = p_google_review_url
  where id = p_restaurant_id
    and management_mode = 'self_service';

  if not found then
    raise exception 'Restaurant not found or owner management is disabled';
  end if;
end;
$$;

revoke all on function public.owner_update_google_review_url(uuid, text)
from public, anon, authenticated;

grant execute on function public.owner_update_google_review_url(uuid, text)
to authenticated;
