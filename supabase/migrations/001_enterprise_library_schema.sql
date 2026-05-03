-- Enterprise Library Management System schema
-- Run in Supabase SQL editor or as a migration.

create extension if not exists pgcrypto;
create extension if not exists unaccent;

create type public.app_role as enum ('super_admin', 'librarian', 'member');
create type public.inventory_status as enum ('available', 'on_loan', 'reserved', 'maintenance', 'lost');
create type public.loan_status as enum ('active', 'returned', 'overdue', 'lost');
create type public.audit_entity as enum ('book', 'inventory_item', 'loan', 'profile');

create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text unique,
  full_name text,
  phone text,
  role public.app_role not null default 'member',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.authors (
  id uuid primary key default gen_random_uuid(),
  full_name text not null,
  bio text,
  birth_date date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.categories (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  description text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.books (
  id uuid primary key default gen_random_uuid(),
  isbn10 text unique,
  isbn13 text unique,
  title text not null,
  subtitle text,
  publisher text,
  language_code text default 'en',
  published_at text,
  page_count integer,
  summary text,
  cover_image_url text,
  search_vector tsvector,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint isbn_present check (isbn10 is not null or isbn13 is not null)
);

create table if not exists public.book_authors (
  book_id uuid not null references public.books(id) on delete cascade,
  author_id uuid not null references public.authors(id) on delete cascade,
  primary key (book_id, author_id)
);

create table if not exists public.book_categories (
  book_id uuid not null references public.books(id) on delete cascade,
  category_id uuid not null references public.categories(id) on delete cascade,
  primary key (book_id, category_id)
);

create table if not exists public.inventory_items (
  id uuid primary key default gen_random_uuid(),
  book_id uuid not null references public.books(id) on delete restrict,
  barcode text not null unique,
  shelf_location text,
  acquisition_cost numeric(10, 2),
  acquired_on date default now(),
  condition_notes text,
  status public.inventory_status not null default 'available',
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.loans (
  id uuid primary key default gen_random_uuid(),
  inventory_item_id uuid not null references public.inventory_items(id) on delete restrict,
  member_id uuid not null references public.profiles(id) on delete restrict,
  approved_by uuid references public.profiles(id),
  checked_out_at timestamptz not null default now(),
  due_at timestamptz not null,
  checked_in_at timestamptz,
  status public.loan_status not null default 'active',
  daily_fine numeric(10,2) not null default 1.00,
  accrued_fine numeric(10,2) not null default 0.00,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint due_after_checkout check (due_at > checked_out_at)
);

create unique index if not exists loans_active_item_unique
  on public.loans (inventory_item_id)
  where status in ('active', 'overdue');

create table if not exists public.audit_logs (
  id bigint generated always as identity primary key,
  actor_id uuid references public.profiles(id),
  entity_type public.audit_entity not null,
  entity_id text not null,
  action text not null,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists books_search_vector_idx on public.books using gin(search_vector);
create index if not exists books_title_idx on public.books using gin(to_tsvector('simple', coalesce(title, '')));
create index if not exists inventory_book_status_idx on public.inventory_items(book_id, status);
create index if not exists loans_member_status_idx on public.loans(member_id, status, due_at);

create or replace function public.books_search_vector_update()
returns trigger
language plpgsql
as $$
begin
  new.search_vector :=
    setweight(to_tsvector('simple', unaccent(coalesce(new.title, ''))), 'A') ||
    setweight(to_tsvector('simple', unaccent(coalesce(new.subtitle, ''))), 'B') ||
    setweight(to_tsvector('simple', unaccent(coalesce(new.publisher, ''))), 'C') ||
    setweight(to_tsvector('simple', unaccent(coalesce(new.summary, ''))), 'D');
  return new;
end;
$$;

drop trigger if exists trg_books_search_vector_update on public.books;
create trigger trg_books_search_vector_update
before insert or update on public.books
for each row execute function public.books_search_vector_update();

create or replace function public.handle_new_user_profile()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, email, full_name, role)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)),
    'member'
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute function public.handle_new_user_profile();

create or replace function public.current_app_role()
returns public.app_role
language sql
stable
as $$
  select role from public.profiles where id = auth.uid()
$$;

create or replace function public.current_is_staff()
returns boolean
language sql
stable
as $$
  select coalesce(public.current_app_role() in ('super_admin', 'librarian'), false)
$$;

create or replace function public.log_audit_event(
  p_entity_type public.audit_entity,
  p_entity_id text,
  p_action text,
  p_metadata jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.audit_logs (actor_id, entity_type, entity_id, action, metadata)
  values (auth.uid(), p_entity_type, p_entity_id, p_action, p_metadata);
end;
$$;

create or replace function public.checkout_inventory_item(
  p_inventory_item_id uuid,
  p_member_id uuid,
  p_due_at timestamptz,
  p_daily_fine numeric default 1.00
)
returns public.loans
language plpgsql
security definer
set search_path = public
as $$
declare
  v_loan public.loans;
begin
  if not public.current_is_staff() then
    raise exception 'Only staff can checkout items';
  end if;

  update public.inventory_items
  set status = 'on_loan'
  where id = p_inventory_item_id and status = 'available';

  if not found then
    raise exception 'Item is not available';
  end if;

  insert into public.loans (inventory_item_id, member_id, approved_by, due_at, daily_fine, status)
  values (p_inventory_item_id, p_member_id, auth.uid(), p_due_at, p_daily_fine, 'active')
  returning * into v_loan;

  perform public.log_audit_event(
    'loan',
    v_loan.id::text,
    'checkout',
    jsonb_build_object('inventory_item_id', p_inventory_item_id, 'member_id', p_member_id)
  );

  return v_loan;
end;
$$;

create or replace function public.checkin_inventory_item(
  p_loan_id uuid
)
returns public.loans
language plpgsql
security definer
set search_path = public
as $$
declare
  v_loan public.loans;
  v_overdue_days integer;
begin
  if not public.current_is_staff() then
    raise exception 'Only staff can checkin items';
  end if;

  update public.loans
  set
    checked_in_at = now(),
    status = 'returned',
    accrued_fine = case
      when now() <= due_at then 0
      else ceil(extract(epoch from (now() - due_at)) / 86400.0)::numeric * daily_fine
    end
  where id = p_loan_id and status in ('active', 'overdue')
  returning * into v_loan;

  if not found then
    raise exception 'Active loan not found';
  end if;

  update public.inventory_items
  set status = 'available'
  where id = v_loan.inventory_item_id;

  v_overdue_days := greatest(0, ceil(extract(epoch from (coalesce(v_loan.checked_in_at, now()) - v_loan.due_at)) / 86400.0)::integer);

  perform public.log_audit_event(
    'loan',
    v_loan.id::text,
    'checkin',
    jsonb_build_object('overdue_days', v_overdue_days, 'fine', v_loan.accrued_fine)
  );

  return v_loan;
end;
$$;

create or replace function public.search_books(p_query text, p_limit integer default 20, p_offset integer default 0)
returns table (
  id uuid,
  title text,
  isbn13 text,
  publisher text,
  published_at text,
  available_count bigint,
  total_count bigint,
  rank real
)
language sql
stable
as $$
  with q as (
    select plainto_tsquery('simple', unaccent(p_query)) as tsq
  )
  select
    b.id,
    b.title,
    b.isbn13,
    b.publisher,
    b.published_at,
    count(*) filter (where i.status = 'available') as available_count,
    count(i.id) as total_count,
    ts_rank_cd(b.search_vector, q.tsq) as rank
  from public.books b
  left join public.inventory_items i on i.book_id = b.id
  cross join q
  where b.search_vector @@ q.tsq
  group by b.id, q.tsq
  order by rank desc, b.title asc
  limit p_limit
  offset p_offset;
$$;

create or replace function public.audit_inventory_changes()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if tg_op = 'INSERT' then
    perform public.log_audit_event('inventory_item', new.id::text, 'insert', to_jsonb(new));
    return new;
  elsif tg_op = 'UPDATE' then
    perform public.log_audit_event(
      'inventory_item',
      new.id::text,
      'update',
      jsonb_build_object('old', to_jsonb(old), 'new', to_jsonb(new))
    );
    return new;
  elsif tg_op = 'DELETE' then
    perform public.log_audit_event('inventory_item', old.id::text, 'delete', to_jsonb(old));
    return old;
  end if;
  return null;
end;
$$;

drop trigger if exists trg_audit_inventory_changes on public.inventory_items;
create trigger trg_audit_inventory_changes
after insert or update or delete on public.inventory_items
for each row execute function public.audit_inventory_changes();

create trigger trg_profiles_updated_at before update on public.profiles
for each row execute function public.set_updated_at();
create trigger trg_authors_updated_at before update on public.authors
for each row execute function public.set_updated_at();
create trigger trg_categories_updated_at before update on public.categories
for each row execute function public.set_updated_at();
create trigger trg_books_updated_at before update on public.books
for each row execute function public.set_updated_at();
create trigger trg_inventory_updated_at before update on public.inventory_items
for each row execute function public.set_updated_at();
create trigger trg_loans_updated_at before update on public.loans
for each row execute function public.set_updated_at();

alter table public.profiles enable row level security;
alter table public.authors enable row level security;
alter table public.categories enable row level security;
alter table public.books enable row level security;
alter table public.book_authors enable row level security;
alter table public.book_categories enable row level security;
alter table public.inventory_items enable row level security;
alter table public.loans enable row level security;
alter table public.audit_logs enable row level security;

create policy "profiles_select_self_or_staff"
on public.profiles for select
using (id = auth.uid() or public.current_is_staff());

create policy "profiles_update_self_or_super_admin"
on public.profiles for update
using (id = auth.uid() or public.current_app_role() = 'super_admin')
with check (id = auth.uid() or public.current_app_role() = 'super_admin');

create policy "books_read_all_authenticated"
on public.books for select
to authenticated
using (true);

create policy "books_write_staff"
on public.books for all
to authenticated
using (public.current_is_staff())
with check (public.current_is_staff());

create policy "authors_read_all_authenticated"
on public.authors for select
to authenticated
using (true);

create policy "authors_write_staff"
on public.authors for all
to authenticated
using (public.current_is_staff())
with check (public.current_is_staff());

create policy "categories_read_all_authenticated"
on public.categories for select
to authenticated
using (true);

create policy "categories_write_staff"
on public.categories for all
to authenticated
using (public.current_is_staff())
with check (public.current_is_staff());

create policy "inventory_read_all_authenticated"
on public.inventory_items for select
to authenticated
using (true);

create policy "inventory_write_staff"
on public.inventory_items for all
to authenticated
using (public.current_is_staff())
with check (public.current_is_staff());

create policy "loans_member_read_own_or_staff"
on public.loans for select
to authenticated
using (member_id = auth.uid() or public.current_is_staff());

create policy "loans_write_staff"
on public.loans for all
to authenticated
using (public.current_is_staff())
with check (public.current_is_staff());

create policy "audit_logs_read_staff"
on public.audit_logs for select
to authenticated
using (public.current_is_staff());

revoke all on function public.checkout_inventory_item(uuid, uuid, timestamptz, numeric) from public;
revoke all on function public.checkin_inventory_item(uuid) from public;
grant execute on function public.checkout_inventory_item(uuid, uuid, timestamptz, numeric) to authenticated;
grant execute on function public.checkin_inventory_item(uuid) to authenticated;
