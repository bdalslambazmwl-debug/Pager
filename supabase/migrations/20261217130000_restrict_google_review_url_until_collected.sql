-- Pager: expose the Google review URL only after the matching order is collected.
-- Keeps token-scoped public access, but limits the returned value to the intended stage.
-- No order or restaurant data is modified.

begin;

create or replace function public.customer_google_review_url_by_token(t uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $customer_google_review$
  select r.google_review_url
  from public.orders o
  join public.restaurants r on r.id = o.restaurant_id
  where o.token = t
    and o.status = 'collected'
  limit 1;
$customer_google_review$;

revoke all on function public.customer_google_review_url_by_token(uuid)
  from public, anon, authenticated;
grant execute on function public.customer_google_review_url_by_token(uuid)
  to anon, authenticated;

commit;
