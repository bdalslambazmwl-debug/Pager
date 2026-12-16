-- Additive mapping: one browser subscription may follow multiple orders.
-- Keep push_subscriptions intact for backward compatibility and rollback.
create table if not exists public.push_subscription_orders (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  endpoint text not null,
  subscription jsonb not null,
  created_at timestamptz not null default now(),
  constraint push_subscription_orders_order_endpoint_key unique (order_id, endpoint)
);

create index if not exists push_subscription_orders_order_id_idx
  on public.push_subscription_orders (order_id);

alter table public.push_subscription_orders enable row level security;

revoke all on table public.push_subscription_orders from anon, authenticated;
grant all on table public.push_subscription_orders to service_role;

-- Preserve legacy subscriptions when the old table exists.
-- Some Staging databases do not have push_subscriptions; in that case the
-- mapping table is created empty and new subscriptions can be saved normally.
do $$
begin
  if to_regclass('public.push_subscriptions') is not null then
    if not exists (
      select 1
      from information_schema.columns
      where table_schema = 'public'
        and table_name = 'push_subscriptions'
        and column_name = 'order_id'
    ) or not exists (
      select 1
      from information_schema.columns
      where table_schema = 'public'
        and table_name = 'push_subscriptions'
        and column_name = 'endpoint'
    ) or not exists (
      select 1
      from information_schema.columns
      where table_schema = 'public'
        and table_name = 'push_subscriptions'
        and column_name = 'subscription'
    ) then
      raise exception 'public.push_subscriptions exists but is missing required columns (order_id, endpoint, subscription); no legacy data was copied.';
    end if;

    insert into public.push_subscription_orders (order_id, endpoint, subscription)
    select order_id, endpoint, subscription
    from public.push_subscriptions
    where order_id is not null
      and endpoint is not null
      and subscription is not null
    on conflict (order_id, endpoint)
    do update set subscription = excluded.subscription;
  else
    raise notice 'public.push_subscriptions is absent; created an empty push_subscription_orders table.';
  end if;
end;
$$;
