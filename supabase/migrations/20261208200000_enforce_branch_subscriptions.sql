-- Enforce branch subscriptions for all new orders, including direct API/RPC calls.
begin;

create or replace function public.enforce_active_branch_subscription()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.branch_subscription_is_active(new.branch_id) then
    raise exception 'Branch subscription is inactive or expired'
      using errcode = 'P0001';
  end if;
  return new;
end;
$$;

drop trigger if exists orders_require_active_branch_subscription on public.orders;
create trigger orders_require_active_branch_subscription
before insert on public.orders
for each row
execute function public.enforce_active_branch_subscription();

revoke all on function public.enforce_active_branch_subscription() from public;

commit;
