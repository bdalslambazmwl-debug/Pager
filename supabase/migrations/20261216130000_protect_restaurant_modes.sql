-- Pager: prevent restaurant members from changing platform-controlled modes.
-- Additive database guard; existing restaurant rows and mode values are preserved.

begin;

create or replace function public.guard_restaurant_platform_modes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $guard_modes$
begin
  if new.system_mode is distinct from old.system_mode
     or new.management_mode is distinct from old.management_mode then
    if coalesce(auth.role(), '') <> 'service_role'
       and not coalesce(public.is_platform_admin(), false) then
      raise exception 'Only a platform administrator may change restaurant modes';
    end if;
  end if;

  return new;
end;
$guard_modes$;

drop trigger if exists restaurants_guard_platform_modes on public.restaurants;

create trigger restaurants_guard_platform_modes
before update of system_mode, management_mode
on public.restaurants
for each row
execute function public.guard_restaurant_platform_modes();

commit;
