# Enterprise Library Management Boilerplate

## High-Level Folder Structure

```txt
app/
  (protected)/
    layout.tsx                  # Protected shell (auth + RBAC guard)
    inventory/
      actions.ts                # Server Actions for book/inventory workflows
      page.tsx                  # Inventory dashboard page (to add)
  (public)/
    login/page.tsx              # Auth entry
    forbidden/page.tsx          # Access denied UI
  api/
    realtime/route.ts           # Optional websocket/realtime helpers
components/
  ui/                           # shadcn/ui components
  inventory/                    # Inventory-specific client components
lib/
  auth/
    roles.ts                    # RBAC role model + helpers
  supabase/
    server.ts                   # SSR Supabase client helper
  validations/
    books.ts                    # Zod schemas for forms/actions
supabase/
  migrations/
    001_enterprise_library_schema.sql
  seed.sql                      # Optional seed users/books/copies
```

## Architecture Notes

- AuthN/AuthZ: Supabase Auth + profile roles (`super_admin`, `librarian`, `member`)
- Data safety: PostgreSQL RLS with staff-only write policies
- Search: PostgreSQL FTS (`books.search_vector`) + `search_books(...)`
- Automated loans: SQL functions `checkout_inventory_item(...)` and `checkin_inventory_item(...)`
- Audit trails: `audit_logs` + inventory change trigger
- Realtime: subscribe to `inventory_items` and `loans` table changes

## Realtime Setup (Supabase Dashboard)

1. Go to **Database > Replication**
2. Add `public.inventory_items` and `public.loans` to the publication
3. In clients, subscribe to channel events on these tables and refresh local cache

## Server-Side Pagination Pattern

- Use SQL `limit + offset` in RPC/search functions
- Use deterministic order (`created_at desc`, `title asc`)
- Return total count separately (`count(*)`) for page controls

## Frontend Composition Pattern

- Server Components: listing pages, query params, pagination, secure fetching
- Client Components: forms, dialogs, scanners, optimistic interactions
- Forms: React Hook Form + Zod resolver for type-safe validation
