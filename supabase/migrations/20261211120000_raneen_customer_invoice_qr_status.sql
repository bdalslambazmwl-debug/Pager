-- Raneen: public customer QR status endpoints.
-- Token-scoped reads only; no customer order listing or direct table access.
-- Apply to Staging only after a verified database backup and explicit approval.

begin;

create or replace function public.customer_invoice_status_by_token(t uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $customer_invoice_status$
  select jsonb_build_object(
    'invoice_number', o.invoice_number,
    'status', o.status
  )
  from public.orders o
  where o.token = t
  limit 1;
$customer_invoice_status$;

revoke all on function public.customer_invoice_status_by_token(uuid) from public;
grant execute on function public.customer_invoice_status_by_token(uuid) to anon, authenticated;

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
  limit 1;
$customer_google_review$;

revoke all on function public.customer_google_review_url_by_token(uuid) from public;
grant execute on function public.customer_google_review_url_by_token(uuid) to anon, authenticated;

commit;
