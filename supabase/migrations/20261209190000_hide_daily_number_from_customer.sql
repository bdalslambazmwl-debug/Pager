-- Raneen staging: hide the daily sequence from customers until cashier saves the POS invoice.
-- Additive and non-destructive.

begin;

create or replace function public.customer_invoice_status_by_token(t uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'number', o.number,
    'status', o.status,
    'invoice_number', nullif(btrim(o.invoice_number), '')
  )
  from public.orders o
  where o.token = t
  limit 1;
$$;

revoke all on function public.customer_invoice_status_by_token(uuid) from public;
grant execute on function public.customer_invoice_status_by_token(uuid) to anon, authenticated;

commit;
