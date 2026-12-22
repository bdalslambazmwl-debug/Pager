# Raneen Menu Import — verified Supabase audit findings

Date: 2026-12-22
Source: read-only SQL audit results supplied from the target Supabase project.
Scope: findings below are limited to the rows returned by that audit; they are not a full database export.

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

The returned policies show:
- Platform administrators have ALL access policies on restaurants, staff, branches, menu_categories, and menu_items.
- Direct owner writes to branches, menu_categories, and menu_items are restricted to staff with role owner and restaurants whose management_mode is self_service.
- Staff read policies exist for branches, categories, and items.
- The returned storage policies authorize staff uploads/updates/deletes in menu-images using the restaurant UUID as the first storage folder segment.
- The audit output includes other order, subscription, and Raneen-post policies; those are outside the menu-import write path.

Do not infer permissions that are not shown in the returned policy rows. In particular, manager write access to menu categories/items was not shown by these policies.

## 3. Verified Storage configuration

Two public buckets were returned:
- menu-images: 5 MiB maximum; image/jpeg, image/png, image/webp only.
- raneen-posts: 5 MiB maximum; image/jpeg, image/png, image/webp only.

The current buckets are public and do not accept PDF. They must not be repurposed for private import drafts or source PDFs.

## 4. Functions returned by the audit

- my_restaurants(): SETOF uuid; SECURITY DEFINER
- branch_subscription_is_active(p_branch_id uuid): boolean; SECURITY DEFINER
- is_raneen_restaurant_owner(p_restaurant_id text): boolean; SECURITY DEFINER
- public_menu_by_slug(p_slug text): jsonb; SECURITY DEFINER
- staff_enforce_two_cashiers_per_branch(): trigger; not SECURITY DEFINER

No import/OCR function appeared in this filtered function result. This is not proof that no unrelated function exists.

## 5. Safe implementation decisions

1. Map reviewed rows to the verified menu schema only:
   - category: restaurant_id, name, sort_order, is_active
   - item: restaurant_id, category_id, name, description, price, image_url, is_available, sort_order
2. Keep extracted rows in an isolated draft response/state. Do not insert into menu_categories or menu_items during extraction.
3. Do not upload source photos/PDFs into the existing public buckets.
4. PDF support requires a separate private upload design and server-side file validation; the existing buckets do not support it.
5. OCR provider, Edge Function authorization, private draft storage, retention/cleanup, and the final confirmation RPC remain unimplemented and must be designed before enabling import.
6. At confirmation, re-check the authenticated user's restaurant access and management mode. Do not assume the owner-facing UI is an authorization boundary.
7. Keep imports additive. Never replace or delete existing menu rows automatically.
8. Preserve current customer menu, QR view-only mode, cashier-only mode, cashier flow, and reports.

## 6. Release boundary

This document records audit findings only. It does not authorize or perform Supabase changes, Storage changes, Edge Function deployment, Vercel deployment, merging, or production release.
