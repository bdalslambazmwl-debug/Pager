-- Pager: keep each branch attached to its original restaurant.
-- Restaurant owners/managers may edit branch details, but cannot transfer ownership.
-- Platform administrators and trusted service-role operations retain control.

begin;

create or replace function public.guard_branch_restaurant_ownership()
returns trigger
language plpgsql
security definer
set search_path = ''
as $guard_branch_owner$
begin
  if new.restaurant_id is distinct from old.restaurant_id then
    if coalesce(auth.role(), '') <> 'service_role'
       and not coalesce(public.is_platform_admin(), false) then
      raise exception 'Only a platform administrator may transfer a branch';
    end if;
  end if;

  return new;
end;
$guard_branch_owner$;

drop trigger if exists branches_guard_restaurant_ownership on public.branches;

create trigger branches_guard_restaurant_ownership
before update of restaurant_id
on public.branches
for each row
execute function public.guard_branch_restaurant_ownership();

commit;
