-- Owner-managed promotional posts shown on the customer's order-tracking page.
-- Additive only: does not modify orders, restaurants, staff roles, or existing menu storage.

begin;

create table if not exists public.customer_posts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  image_path text not null,
  caption text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  constraint customer_posts_caption_length check (caption is null or char_length(caption) <= 500),
  constraint customer_posts_image_path_format check (
    image_path ~ '^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}\.(jpg|png|webp)$'
  )
);

create index if not exists customer_posts_restaurant_created_idx
  on public.customer_posts (restaurant_id, created_at desc);

alter table public.customer_posts enable row level security;
revoke all on table public.customer_posts from public, anon, authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('raneen-posts', 'raneen-posts', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

create or replace function public.is_raneen_restaurant_owner(p_restaurant_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null and exists (
    select 1
    from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id::text = p_restaurant_id
      and s.role = 'owner'
  );
$$;

revoke all on function public.is_raneen_restaurant_owner(text) from public, anon, authenticated;
grant execute on function public.is_raneen_restaurant_owner(text) to authenticated;

drop policy if exists raneen_posts_owner_upload on storage.objects;
create policy raneen_posts_owner_upload
on storage.objects for insert to authenticated
with check (
  bucket_id = 'raneen-posts'
  and public.is_raneen_restaurant_owner((storage.foldername(name))[1])
);

drop policy if exists raneen_posts_owner_delete on storage.objects;
create policy raneen_posts_owner_delete
on storage.objects for delete to authenticated
using (
  bucket_id = 'raneen-posts'
  and public.is_raneen_restaurant_owner((storage.foldername(name))[1])
);

create or replace function public.owner_list_customer_posts(p_restaurant_id uuid)
returns table (id uuid, image_path text, caption text, created_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = p_restaurant_id
      and s.role = 'owner'
  ) then
    raise exception 'Not authorized to manage posts for this restaurant';
  end if;

  return query
  select p.id, p.image_path, p.caption, p.created_at
  from public.customer_posts p
  where p.restaurant_id = p_restaurant_id
  order by p.created_at desc;
end;
$$;

create or replace function public.owner_create_customer_post(
  p_restaurant_id uuid,
  p_image_path text,
  p_caption text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = p_restaurant_id
      and s.role = 'owner'
  ) then
    raise exception 'Not authorized to manage posts for this restaurant';
  end if;

  if p_image_path is null
     or p_image_path !~ ('^' || p_restaurant_id::text || '/[0-9a-fA-F-]{36}\.(jpg|png|webp)$') then
    raise exception 'Invalid post image path';
  end if;

  if not exists (
    select 1 from storage.objects o
    where o.bucket_id = 'raneen-posts'
      and o.name = p_image_path
  ) then
    raise exception 'Post image must be uploaded before publishing';
  end if;

  if p_caption is not null and char_length(p_caption) > 500 then
    raise exception 'Post caption must be 500 characters or fewer';
  end if;

  insert into public.customer_posts (restaurant_id, image_path, caption)
  values (p_restaurant_id, p_image_path, nullif(btrim(p_caption), ''))
  returning id into v_id;

  return v_id;
end;
$$;

create or replace function public.owner_delete_customer_post(
  p_restaurant_id uuid,
  p_post_id uuid
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_image_path text;
begin
  if auth.uid() is null or not exists (
    select 1 from public.staff s
    where s.user_id = auth.uid()
      and s.restaurant_id = p_restaurant_id
      and s.role = 'owner'
  ) then
    raise exception 'Not authorized to manage posts for this restaurant';
  end if;

  delete from public.customer_posts p
  where p.id = p_post_id
    and p.restaurant_id = p_restaurant_id
  returning p.image_path into v_image_path;

  return v_image_path;
end;
$$;

create or replace function public.customer_posts_by_token(t uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'image_path', p.image_path,
        'caption', p.caption
      ) order by p.created_at desc
    ),
    '[]'::jsonb
  )
  from public.orders o
  join public.customer_posts p on p.restaurant_id = o.restaurant_id
  where o.token = t
    and p.is_active = true;
$$;

revoke all on function public.owner_list_customer_posts(uuid) from public, anon, authenticated;
revoke all on function public.owner_create_customer_post(uuid, text, text) from public, anon, authenticated;
revoke all on function public.owner_delete_customer_post(uuid, uuid) from public, anon, authenticated;
revoke all on function public.customer_posts_by_token(uuid) from public, authenticated;

grant execute on function public.owner_list_customer_posts(uuid) to authenticated;
grant execute on function public.owner_create_customer_post(uuid, text, text) to authenticated;
grant execute on function public.owner_delete_customer_post(uuid, uuid) to authenticated;
grant execute on function public.customer_posts_by_token(uuid) to anon, authenticated;

commit;
