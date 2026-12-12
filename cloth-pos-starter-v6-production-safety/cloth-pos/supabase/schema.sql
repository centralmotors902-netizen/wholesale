-- Cloth POS database for Supabase (run in SQL Editor).
create extension if not exists pgcrypto;

create table if not exists public.products (
 id uuid primary key default gen_random_uuid(), name text not null, code text unique,
 fabric_type text, color text, unit text not null default 'meter' check (unit in ('meter','yard')),
 purchase_rate numeric(12,2) not null default 0, sale_rate numeric(12,2) not null default 0,
 stock_meters numeric(12,2) not null default 0, stitched_stock integer not null default 0,
 created_at timestamptz not null default now()
);
create table if not exists public.vendors (
 id uuid primary key default gen_random_uuid(), name text not null, phone text, address text, notes text, created_at timestamptz not null default now()
);
create table if not exists public.tailors (
 id uuid primary key default gen_random_uuid(), name text not null, phone text, address text, notes text, created_at timestamptz not null default now()
);
create table if not exists public.customers (
 id uuid primary key default gen_random_uuid(), name text not null, phone text, address text, notes text, created_at timestamptz not null default now()
);
create table if not exists public.purchases (
 id uuid primary key default gen_random_uuid(), date date not null default current_date,
 vendor_id uuid not null references public.vendors(id), product_id uuid not null references public.products(id),
 meters numeric(12,2) not null check (meters > 0), unit_price numeric(12,2) not null default 0,
 total numeric(12,2) not null default 0, paid numeric(12,2) not null default 0, notes text, created_at timestamptz not null default now()
);
create table if not exists public.tailor_issues (
 id uuid primary key default gen_random_uuid(), date date not null default current_date,
 tailor_id uuid not null references public.tailors(id), product_id uuid not null references public.products(id),
 meters numeric(12,2) not null check (meters > 0), status text not null default 'open' check (status in ('open','closed')),
 notes text, created_at timestamptz not null default now()
);
create table if not exists public.tailor_returns (
 id uuid primary key default gen_random_uuid(), date date not null default current_date,
 issue_id uuid not null references public.tailor_issues(id), stitched_pieces integer not null default 0 check (stitched_pieces >= 0),
 unstitched_meters numeric(12,2) not null default 0 check (unstitched_meters >= 0), notes text, created_at timestamptz not null default now()
);
create table if not exists public.sales (
 id uuid primary key default gen_random_uuid(), date date not null default current_date,
 customer_id uuid references public.customers(id), product_id uuid not null references public.products(id),
 qty integer not null check (qty > 0), unit_price numeric(12,2) not null default 0,
 total numeric(12,2) not null default 0, paid numeric(12,2) not null default 0, notes text, created_at timestamptz not null default now()
);

-- Stock updates happen automatically whenever a transaction is saved.
create or replace function public.apply_purchase_stock() returns trigger language plpgsql as $$
begin update public.products set stock_meters = stock_meters + new.meters where id = new.product_id; return new; end; $$;
drop trigger if exists purchases_stock_insert on public.purchases;
create trigger purchases_stock_insert after insert on public.purchases for each row execute function public.apply_purchase_stock();

create or replace function public.apply_tailor_issue_stock() returns trigger language plpgsql as $$
declare available numeric;
begin
 select stock_meters into available from public.products where id = new.product_id for update;
 if available < new.meters then raise exception 'Not enough cloth in shop. Available: % meters', available; end if;
 update public.products set stock_meters = stock_meters - new.meters where id = new.product_id;
 return new;
end; $$;
drop trigger if exists tailor_issue_stock_insert on public.tailor_issues;
create trigger tailor_issue_stock_insert before insert on public.tailor_issues for each row execute function public.apply_tailor_issue_stock();

create or replace function public.apply_tailor_return_stock() returns trigger language plpgsql as $$
declare pid uuid;
begin
 select product_id into pid from public.tailor_issues where id = new.issue_id;
 if pid is null then raise exception 'Tailor issue not found'; end if;
 update public.products set stock_meters = stock_meters + new.unstitched_meters, stitched_stock = stitched_stock + new.stitched_pieces where id = pid;
 return new;
end; $$;
drop trigger if exists tailor_return_stock_insert on public.tailor_returns;
create trigger tailor_return_stock_insert after insert on public.tailor_returns for each row execute function public.apply_tailor_return_stock();

create or replace function public.apply_sale_stock() returns trigger language plpgsql as $$
declare available integer;
begin
 select stitched_stock into available from public.products where id = new.product_id for update;
 if available < new.qty then raise exception 'Not enough stitched stock. Available: % pieces', available; end if;
 update public.products set stitched_stock = stitched_stock - new.qty where id = new.product_id;
 return new;
end; $$;
drop trigger if exists sales_stock_insert on public.sales;
create trigger sales_stock_insert before insert on public.sales for each row execute function public.apply_sale_stock();

-- Simple single-shop access: users must sign in. Create users in Supabase Authentication.
do $$ declare t text; begin
 foreach t in array array['products','vendors','tailors','customers','purchases','tailor_issues','tailor_returns','sales'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('drop policy if exists "Authenticated users can manage %I" on public.%I',t,t);
  execute format('create policy "Authenticated users can manage %I" on public.%I for all to authenticated using (true) with check (true)',t,t);
 end loop;
end $$;

-- Apparel-style finished inventory: one row per style + size + colour.
-- Run this updated schema on an existing starter database as well; these changes are additive.
create table if not exists public.garment_variants (
 id uuid primary key default gen_random_uuid(),
 name text not null,
 article_code text,
 category text not null default 'General',
 size text not null default 'Free Size',
 color text,
 cost_price numeric(12,2) not null default 0,
 sale_price numeric(12,2) not null default 0,
 stock_pieces integer not null default 0 check (stock_pieces >= 0),
 created_at timestamptz not null default now()
);

alter table public.tailor_returns
 add column if not exists garment_variant_id uuid references public.garment_variants(id),
 add column if not exists is_final_return boolean not null default false;
alter table public.sales
 add column if not exists garment_variant_id uuid references public.garment_variants(id);
alter table public.sales alter column product_id drop not null;

-- A tailor return can add finished garments to the exact style/size/colour SKU.
create or replace function public.apply_tailor_return_stock() returns trigger language plpgsql as $$
declare pid uuid;
begin
 select product_id into pid from public.tailor_issues where id = new.issue_id;
 if pid is null then raise exception 'Tailor issue not found'; end if;
 if new.stitched_pieces > 0 and new.garment_variant_id is null then
   raise exception 'Select the finished garment variant for returned stitched pieces';
 end if;
 update public.products set stock_meters = stock_meters + new.unstitched_meters where id = pid;
 if new.stitched_pieces > 0 then
   update public.garment_variants set stock_pieces = stock_pieces + new.stitched_pieces where id = new.garment_variant_id;
 end if;
 if new.is_final_return then
   update public.tailor_issues set status = 'closed' where id = new.issue_id;
 end if;
 return new;
end; $$;

-- Sales now reduce the selected size/colour variant. Legacy product-based sales remain supported.
create or replace function public.apply_sale_stock() returns trigger language plpgsql as $$
declare available integer;
begin
 if new.garment_variant_id is not null then
   select stock_pieces into available from public.garment_variants where id = new.garment_variant_id for update;
   if available is null then raise exception 'Garment variant not found'; end if;
   if available < new.qty then raise exception 'Not enough garment stock. Available: % pieces', available; end if;
   update public.garment_variants set stock_pieces = stock_pieces - new.qty where id = new.garment_variant_id;
 else
   select stitched_stock into available from public.products where id = new.product_id for update;
   if available is null or available < new.qty then raise exception 'Not enough legacy stitched stock'; end if;
   update public.products set stitched_stock = stitched_stock - new.qty where id = new.product_id;
 end if;
 return new;
end; $$;

alter table public.garment_variants enable row level security;
drop policy if exists "Authenticated users can manage garment_variants" on public.garment_variants;
create policy "Authenticated users can manage garment_variants" on public.garment_variants
 for all to authenticated using (true) with check (true);


-- Shop profile used on printed sale receipts. One profile per shop.
create table if not exists public.shop_settings (
 id integer primary key default 1 check (id = 1),
 shop_name text not null default 'Cloth POS',
 phone text,
 address text,
 footer_note text default 'Thank you for shopping with us!',
 updated_at timestamptz not null default now()
);
alter table public.shop_settings enable row level security;
drop policy if exists "Authenticated users can manage shop_settings" on public.shop_settings;
create policy "Authenticated users can manage shop_settings" on public.shop_settings
 for all to authenticated using (true) with check (true);

-- ================================================================
-- VERSION 6 PRODUCTION SAFETY MIGRATION
-- Apply after taking a Supabase backup. Designed for this single-shop POS.
-- ================================================================

-- Membership allow-list: authenticated accounts have no shop access until
-- explicitly added here by the owner in the Supabase SQL Editor.
create table if not exists public.shop_members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'staff' check (role in ('owner','staff')),
  enabled boolean not null default true,
  created_at timestamptz not null default now()
);
alter table public.shop_members enable row level security;
drop policy if exists "Members can read own membership" on public.shop_members;
create policy "Members can read own membership" on public.shop_members
  for select to authenticated using (user_id = auth.uid());
create or replace function public.is_shop_owner()
returns boolean language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.shop_members where user_id = auth.uid() and role = 'owner' and enabled = true); $$;
revoke all on function public.is_shop_owner() from public;
grant execute on function public.is_shop_owner() to authenticated;
drop policy if exists "Owners manage shop members" on public.shop_members;
create policy "Owners manage shop members" on public.shop_members
  for all to authenticated using (public.is_shop_owner()) with check (public.is_shop_owner());

create or replace function public.is_active_shop_member()
returns boolean language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.shop_members where user_id = auth.uid() and enabled = true); $$;
revoke all on function public.is_active_shop_member() from public;
grant execute on function public.is_active_shop_member() to authenticated;

-- Replace permissive "any authenticated user" policies with membership checks.
do $$ declare t text; begin
  foreach t in array array['products','garment_variants','vendors','tailors','customers','purchases','tailor_issues','tailor_returns','sales','shop_settings'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists %I on public.%I', 'Authenticated users can manage '||t, t);
    execute format('drop policy if exists %I on public.%I', 'Active shop members manage '||t, t);
    execute format('create policy %I on public.%I for all to authenticated using (public.is_active_shop_member()) with check (public.is_active_shop_member())', 'Active shop members manage '||t, t);
  end loop;
end $$;

-- Validate payments for new/changed records. Existing historical rows are not
-- blocked if they predate this validation.
do $$ begin
  if not exists (select 1 from pg_constraint where conname='purchases_paid_not_over_total') then
    alter table public.purchases add constraint purchases_paid_not_over_total check (paid >= 0 and paid <= total) not valid;
  end if;
  if not exists (select 1 from pg_constraint where conname='sales_paid_not_over_total') then
    alter table public.sales add constraint sales_paid_not_over_total check (paid >= 0 and paid <= total) not valid;
  end if;
end $$;

-- Purchase stock: reverse old quantity on edit/delete, apply new quantity on insert/edit.
drop trigger if exists purchases_stock_insert on public.purchases;
drop trigger if exists purchases_stock_v6 on public.purchases;
create or replace function public.sync_purchase_stock_v6() returns trigger
language plpgsql security definer set search_path=public as $$
begin
  if tg_op in ('UPDATE','DELETE') then
    update public.products set stock_meters = stock_meters - old.meters where id=old.product_id and stock_meters >= old.meters;
    if not found then raise exception 'Cannot remove this purchase: some of its cloth is already issued or sold.'; end if;
  end if;
  if tg_op in ('INSERT','UPDATE') then
    update public.products set stock_meters = stock_meters + new.meters where id=new.product_id;
    if not found then raise exception 'Selected cloth product does not exist.'; end if;
    return new;
  end if;
  return old;
end; $$;
create trigger purchases_stock_v6 before insert or update or delete on public.purchases
for each row execute function public.sync_purchase_stock_v6();

-- Tailor issue: return cloth to shop when an issue is deleted/changed, then
-- deduct the replacement issue. An issue with returns cannot be edited/deleted.
drop trigger if exists tailor_issue_stock_insert on public.tailor_issues;
drop trigger if exists tailor_issue_stock_v6 on public.tailor_issues;
create or replace function public.sync_tailor_issue_stock_v6() returns trigger
language plpgsql security definer set search_path=public as $$
declare available numeric;
begin
  -- Status/date/note-only updates do not move stock. This also permits the
  -- return trigger to close/reopen a job after recording a return.
  if tg_op='UPDATE' and new.product_id=old.product_id and new.meters=old.meters then
    return new;
  end if;
  if tg_op in ('UPDATE','DELETE') then
    if exists (select 1 from public.tailor_returns where issue_id=old.id) then
      raise exception 'This tailor issue already has returns. Do not edit or delete it; correct the return records first.';
    end if;
    update public.products set stock_meters=stock_meters+old.meters where id=old.product_id;
  end if;
  if tg_op in ('INSERT','UPDATE') then
    select stock_meters into available from public.products where id=new.product_id for update;
    if available is null then raise exception 'Selected cloth product does not exist.'; end if;
    if available < new.meters then raise exception 'Not enough cloth in shop. Available: % meters', available; end if;
    update public.products set stock_meters=stock_meters-new.meters where id=new.product_id;
    return new;
  end if;
  return old;
end; $$;
create trigger tailor_issue_stock_v6 before insert or update or delete on public.tailor_issues
for each row execute function public.sync_tailor_issue_stock_v6();

-- Tailor return: reverse stock effects on update/delete, then apply the new
-- return. Prevents duplicate returns from adding inventory twice.
drop trigger if exists tailor_return_stock_insert on public.tailor_returns;
drop trigger if exists tailor_return_stock_v6 on public.tailor_returns;
create or replace function public.sync_tailor_return_stock_v6() returns trigger
language plpgsql security definer set search_path=public as $$
declare issue_product uuid; issue_limit numeric; already_returned numeric; issue_state text;
begin
  if tg_op in ('UPDATE','DELETE') then
    select product_id into issue_product from public.tailor_issues where id=old.issue_id;
    if issue_product is not null then
      update public.products set stock_meters=stock_meters-old.unstitched_meters where id=issue_product and stock_meters>=old.unstitched_meters;
      if not found then raise exception 'Cannot reverse this return because the returned cloth is no longer available in stock.'; end if;
    end if;
    if old.stitched_pieces>0 then
      update public.garment_variants set stock_pieces=stock_pieces-old.stitched_pieces where id=old.garment_variant_id and stock_pieces>=old.stitched_pieces;
      if not found then raise exception 'Cannot reverse this return because some finished garments have already been sold.'; end if;
    end if;
    if old.is_final_return then
      update public.tailor_issues i set status=case when exists(select 1 from public.tailor_returns r where r.issue_id=i.id and r.is_final_return and r.id<>old.id) then 'closed' else 'open' end where i.id=old.issue_id;
    end if;
  end if;
  if tg_op in ('INSERT','UPDATE') then
    select product_id, meters, status into issue_product, issue_limit, issue_state
      from public.tailor_issues where id=new.issue_id for update;
    if issue_product is null then raise exception 'Tailor issue not found.'; end if;
    if issue_state='closed' and not (tg_op='UPDATE' and old.issue_id=new.issue_id) then
      raise exception 'This tailor job is already closed.';
    end if;
    if new.stitched_pieces>0 and new.garment_variant_id is null then
      raise exception 'Select a garment variant for stitched pieces.';
    end if;
    select coalesce(sum(unstitched_meters),0) into already_returned
      from public.tailor_returns where issue_id=new.issue_id
      and (tg_op='INSERT' or id<>new.id);
    if already_returned + new.unstitched_meters > issue_limit then
      raise exception 'Unused cloth returned cannot exceed the cloth originally issued (% meters).', issue_limit;
    end if;
    update public.products set stock_meters=stock_meters+new.unstitched_meters where id=issue_product;
    if new.stitched_pieces>0 then
      update public.garment_variants set stock_pieces=stock_pieces+new.stitched_pieces where id=new.garment_variant_id;
      if not found then raise exception 'Selected garment variant does not exist.'; end if;
    end if;
    if new.is_final_return then update public.tailor_issues set status='closed' where id=new.issue_id; end if;
    return new;
  end if;
  if tg_op='DELETE' then
    update public.tailor_issues i set status=case when exists(select 1 from public.tailor_returns r where r.issue_id=i.id and r.is_final_return and r.id<>old.id) then 'closed' else 'open' end where i.id=old.issue_id;
    return old;
  end if;
  return old;
end; $$;
create trigger tailor_return_stock_v6 before insert or update or delete on public.tailor_returns
for each row execute function public.sync_tailor_return_stock_v6();

-- Sales: restore old SKU stock before an edit/delete, then deduct new quantity.
drop trigger if exists sales_stock_insert on public.sales;
drop trigger if exists sales_stock_v6 on public.sales;
create or replace function public.sync_sale_stock_v6() returns trigger
language plpgsql security definer set search_path=public as $$
declare available integer;
begin
  if tg_op in ('UPDATE','DELETE') then
    if old.garment_variant_id is not null then
      update public.garment_variants set stock_pieces=stock_pieces+old.qty where id=old.garment_variant_id;
    elsif old.product_id is not null then
      update public.products set stitched_stock=stitched_stock+old.qty where id=old.product_id;
    end if;
  end if;
  if tg_op in ('INSERT','UPDATE') then
    if new.garment_variant_id is not null then
      select stock_pieces into available from public.garment_variants where id=new.garment_variant_id for update;
      if available is null or available<new.qty then raise exception 'Not enough garment stock. Available: % pieces', coalesce(available,0); end if;
      update public.garment_variants set stock_pieces=stock_pieces-new.qty where id=new.garment_variant_id;
    elsif new.product_id is not null then
      select stitched_stock into available from public.products where id=new.product_id for update;
      if available is null or available<new.qty then raise exception 'Not enough legacy stitched stock.'; end if;
      update public.products set stitched_stock=stitched_stock-new.qty where id=new.product_id;
    else
      raise exception 'Select a garment variant before saving a sale.';
    end if;
    return new;
  end if;
  return old;
end; $$;
create trigger sales_stock_v6 before insert or update or delete on public.sales
for each row execute function public.sync_sale_stock_v6();

-- Important: do not expose this project to anonymous users. Add the owner after
-- creating the account in Supabase Authentication > Users:
-- insert into public.shop_members(user_id, role, enabled)
-- values ('PASTE_AUTH_USER_UUID_HERE', 'owner', true);
