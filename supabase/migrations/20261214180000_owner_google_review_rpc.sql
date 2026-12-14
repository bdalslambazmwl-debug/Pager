-- Narrow owner-only update for the restaurant Google review URL.
-- Safe additive migration: does not change existing data or table privileges.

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
    where s.user_id = auth.uid()
      and s.restaurant_id = p_restaurant_id
      and s.role = 'owner'
  ) then
    raise exception 'Not authorized to update this restaurant';
  end if;

  update public.restaurants
  set google_review_url = p_google_review_url
  where id = p_restaurant_id;
end;
$$;

revoke all on function public.owner_update_google_review_url(uuid, text)
from public, anon, authenticated;

grant execute on function public.owner_update_google_review_url(uuid, text)
to authenticated;
