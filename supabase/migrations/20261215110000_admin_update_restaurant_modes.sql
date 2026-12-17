-- Pager: platform-admin mode update RPC.
-- Additive, narrowly scoped; does not alter existing restaurant data.

begin;

create or replace function public.admin_update_restaurant_modes(
  p_restaurant_id uuid,
  p_system_mode text default null,
  p_management_mode text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $admin_modes$
begin
  if auth.uid() is null or not public.is_platform_admin() then
    raise exception 'Platform administrator access required';
  end if;

  if p_restaurant_id is null
     or (p_system_mode is null and p_management_mode is null) then
    raise exception 'Restaurant and at least one mode are required';
  end if;

  if p_system_mode is not null
     and p_system_mode not in ('online_cashier', 'cashier_only') then
    raise exception 'Invalid system mode';
  end if;

  if p_management_mode is not null
     and p_management_mode not in ('self_service', 'managed_by_raneen') then
    raise exception 'Invalid management mode';
  end if;

  update public.restaurants r
  set system_mode = coalesce(p_system_mode, r.system_mode),
      management_mode = coalesce(p_management_mode, r.management_mode)
  where r.id = p_restaurant_id;

  if not found then
    raise exception 'Restaurant not found';
  end if;
end;
$admin_modes$;

revoke all on function public.admin_update_restaurant_modes(uuid, text, text)
  from public, anon;
grant execute on function public.admin_update_restaurant_modes(uuid, text, text)
  to authenticated;

commit;
