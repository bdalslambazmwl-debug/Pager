-- Pager: complete cashier-only order fields and customer QR status RPCs.
-- Additive and non-destructive: keeps existing orders and backfills their Riyadh order date.

begin;

alter table public.orders
  add column if not exists order_day date,
  add column if not exists invoice_number text;

update public.orders
set order_day = (created_at at time zone 'Asia/Riyadh')::date
where order_day is null
  and created_at is not null;

alter table public.orders
  alter column order_day
  set default ((now() at time zone 'Asia/Riyadh')::date);

create or replace function public.customer_invoice_status_by_token(t text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'status', o.status,
    'invoice_number', o.invoice_number
  )
  from public.orders o
  where o.token::text = nullif(btrim(t), '')
  limit 1;
$$;

revoke all on function public.customer_invoice_status_by_token(text) from public;
grant execute on function public.customer_invoice_status_by_token(text) to anon, authenticated;

create or replace function public.customer_google_review_url_by_token(t text)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select r.google_review_url
  from public.orders o
  join public.restaurants r on r.id = o.restaurant_id
  where o.token::text = nullif(btrim(t), '')
  limit 1;
$$;

revoke all on function public.customer_google_review_url_by_token(text) from public;
grant execute on function public.customer_google_review_url_by_token(text) to anon, authenticated;

commit;
