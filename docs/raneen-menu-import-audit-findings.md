# Raneen Menu Import — verified Supabase audit findings

Date: 2026-12-22
Source: read-only SQL audit results supplied from the target Supabase project.
Scope: findings below are limited to the rows returned by that audit.

## 1. Verified menu schema

### restaurants
- id: uuid, required
- name: text, required
- slug: text, required
- system_mode: text, required
- management_mode: text, required
- google_review_url: text, nullable
- created_at: timestamptz, nullable

### menu_categories
- id: uuid, required
- restaurant_id: uuid, required
- name: text, required
- sort_order: integer, required
- is_active: boolean, required
- created_at: timestamptz, required

### menu_items
- id: uuid, required
- restaurant_id: uuid, required
- category_id: uuid, nullable
- name: text, required
- description: text, nullable
- price: numeric, required
- image_url: text, nullable
- is_available: boolean, required
- sort_order: integer, required
- created_at: timestamptz, required

The audit also confirmed branch fields (id, restaurant_id, name, created_at, is_active) and staff fields (user_id, restaurant_id, role, username, branch_id).

## 2. Verified access controls

RLS is enabled and not forced on restaurants, branches, menu_categories, menu_items, staff, orders, and order_items.

Returned policies show:
- Platform administrators have ALL access policies on restaurants, staff, branches, menu_categories, and menu_items.
- Direct owner writes to branches, menu_categories, and menu_items are restricted to staff with role owner and restaurants whose management_mode is self_service.
- Staff read policies exist for branches, categories, and items.
- Existing menu image Storage policies authorize staff uploads/updates/deletes in menu-images using the restaurant UUID as the first storage folder segment.
- Other returned order, subscription, and Raneen-post policies are outside the menu-import write path.

Do not infer permissions that are not shown. Manager write access to categories/items was not shown by these policies.

## 3. Verified Storage configuration

Two public buckets were returned:
- menu-images: 5 MiB maximum; image/jpeg, image/png, image/webp only.
- raneen-posts: 5 MiB maximum; image/jpeg, image/png, image/webp only.

The selected feature scope is image-only (JPG, PNG, WebP). However, these existing buckets are public and must not be repurposed for private import drafts or source photos.

## 4. Functions returned by the audit

- my_restaurants(): SETOF uuid; SECURITY DEFINER
- branch_subscription_is_active(p_branch_id uuid): boolean; SECURITY DEFINER
- is_raneen_restaurant_owner(p_restaurant_id text): boolean; SECURITY DEFINER
- public_menu_by_slug(p_slug text): jsonb; SECURITY DEFINER
- staff_enforce_two_cashiers_per_branch(): trigger; not SECURITY DEFINER

No import/OCR function appeared in the filtered result. This does not prove no unrelated function exists.

## 5. Safe implementation decisions

1. Map reviewed rows to the verified menu schema only:
   - category: restaurant_id, name, sort_order, is_active
   - item: restaurant_id, category_id, name, description, price, image_url, is_available, sort_order
2. Keep extracted rows in an isolated draft. Do not insert into menu_categories or menu_items during extraction.
3. Use a separate private, short-lived image intake design; do not use the existing public buckets for source images.
4. OCR provider, authorization, private draft handling, retention/cleanup, and confirmation RPC remain unimplemented and require design before enabling import.
5. At confirmation, re-check authenticated user access and management mode. The owner UI is not an authorization boundary.
6. Keep imports additive. Never replace or delete existing menu rows automatically.
7. Preserve current customer menu, QR view-only mode, cashier-only mode, cashier flow, and reports.

## 6. Release boundary

This document records audit findings and the image-only scope. It does not authorize or perform Supabase changes, Storage changes, Edge Function deployment, Vercel deployment, merging, or production release.
