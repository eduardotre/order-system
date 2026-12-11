-- Order System: temporary sales order capture while the ERP is down.
-- Auditable: every insert/update/soft-delete on orders and order_lines is written
-- to public.audit_log (append-only). Hard deletes are blocked.

create schema if not exists private;

-- ---------------------------------------------------------------- profiles
create table public.profiles (
  id         uuid primary key references auth.users(id) on delete restrict,
  email      text not null,
  full_name  text not null default '',
  is_admin   boolean not null default false,
  active     boolean not null default false,   -- only admin-created users are activated
  created_at timestamptz not null default now()
);
alter table public.profiles enable row level security;

create or replace function private.is_member() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles where id = (select auth.uid()) and active)
$$;
create or replace function private.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles where id = (select auth.uid()) and active and is_admin)
$$;
grant usage on schema private to authenticated;
grant execute on function private.is_member(), private.is_admin() to authenticated;

-- new auth users get an inactive profile; the admin-users function activates them
create or replace function private.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, email, full_name)
  values (new.id, new.email, coalesce(new.raw_user_meta_data->>'full_name', ''))
  on conflict (id) do nothing;
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function private.handle_new_user();

create policy "read own profile or all if admin" on public.profiles
  for select to authenticated
  using (id = (select auth.uid()) or (select private.is_admin()));
create policy "admins update profiles" on public.profiles
  for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));

-- ---------------------------------------------------------------- orders
create table public.orders (
  id               uuid primary key default gen_random_uuid(),
  order_no         bigint generated always as identity (start with 1001) unique,
  order_date       date not null default current_date,
  customer_name    text not null check (length(trim(customer_name)) > 0),
  salesperson_id   uuid not null default auth.uid() references public.profiles(id),
  salesperson_name text not null default '',
  notes            text not null default '',
  erp_entered      boolean not null default false,
  erp_order_ref    text,
  erp_entered_at   timestamptz,
  erp_entered_by   uuid references public.profiles(id),
  created_at       timestamptz not null default now(),
  created_by       uuid not null default auth.uid() references public.profiles(id),
  updated_at       timestamptz not null default now(),
  updated_by       uuid references public.profiles(id),
  deleted_at       timestamptz,
  deleted_by       uuid references public.profiles(id)
);
create index on public.orders (order_date);
create index on public.orders (salesperson_id);
create index on public.orders (erp_entered) where deleted_at is null;
alter table public.orders enable row level security;

create table public.order_lines (
  id          uuid primary key default gen_random_uuid(),
  order_id    uuid not null references public.orders(id) on delete restrict,
  line_no     integer not null,
  product     text not null check (length(trim(product)) > 0),
  quantity    numeric(14,4) not null check (quantity > 0),
  unit        text not null default '',
  unit_price  numeric(14,4) not null check (unit_price >= 0),
  line_total  numeric(18,4) generated always as (round(quantity * unit_price, 4)) stored,
  created_at  timestamptz not null default now(),
  created_by  uuid not null default auth.uid() references public.profiles(id),
  updated_at  timestamptz not null default now(),
  updated_by  uuid references public.profiles(id),
  deleted_at  timestamptz,
  deleted_by  uuid references public.profiles(id)
);
create index on public.order_lines (order_id);
alter table public.order_lines enable row level security;

-- Salespeople: read/insert/update their own orders while not yet entered in ERP.
-- Admins: everything except hard delete.
create policy "read own or admin" on public.orders for select to authenticated
  using ((select private.is_admin()) or (salesperson_id = (select auth.uid()) and (select private.is_member())));
create policy "insert own" on public.orders for insert to authenticated
  with check ((select private.is_member()) and salesperson_id = (select auth.uid()) and created_by = (select auth.uid()));
create policy "update own open or admin" on public.orders for update to authenticated
  using ((select private.is_admin()) or (salesperson_id = (select auth.uid()) and not erp_entered and deleted_at is null and (select private.is_member())))
  with check ((select private.is_admin()) or (salesperson_id = (select auth.uid()) and not erp_entered));

create policy "read lines of visible orders" on public.order_lines for select to authenticated
  using (exists (select 1 from public.orders o where o.id = order_id));
create policy "insert lines on editable orders" on public.order_lines for insert to authenticated
  with check ((select private.is_member()) and created_by = (select auth.uid()) and exists (
    select 1 from public.orders o where o.id = order_id and o.deleted_at is null
      and ((select private.is_admin()) or (o.salesperson_id = (select auth.uid()) and not o.erp_entered))));
create policy "update lines on editable orders" on public.order_lines for update to authenticated
  using (exists (
    select 1 from public.orders o where o.id = order_id
      and ((select private.is_admin()) or (o.salesperson_id = (select auth.uid()) and not o.erp_entered and o.deleted_at is null))));
-- no DELETE policies anywhere: deletes are soft (deleted_at)

-- ---------------------------------------------------------------- audit log
create table public.audit_log (
  id          bigint generated always as identity primary key,
  changed_at  timestamptz not null default clock_timestamp(),
  changed_by  uuid,
  changed_by_email text,
  table_name  text not null,
  record_id   uuid not null,
  order_id    uuid,
  order_no    bigint,
  action      text not null check (action in ('INSERT','UPDATE','DELETE','RESTORE','ERP_ENTERED','ERP_UNMARKED')),
  old_data    jsonb,
  new_data    jsonb,
  changed_fields text[]
);
create index on public.audit_log (order_id, changed_at);
create index on public.audit_log (changed_at);
alter table public.audit_log enable row level security;
create policy "admins read audit, users read own order audit" on public.audit_log for select to authenticated
  using ((select private.is_admin()) or exists (select 1 from public.orders o where o.id = order_id));
-- no insert/update/delete policies: only the security-definer trigger writes here
revoke insert, update, delete, truncate on public.audit_log from anon, authenticated;

create or replace function private.audit_log_immutable() returns trigger
language plpgsql as $$
begin
  raise exception 'audit_log is append-only';
end $$;
create trigger audit_log_no_update before update or delete on public.audit_log
  for each row execute function private.audit_log_immutable();
create trigger audit_log_no_truncate before truncate on public.audit_log
  for each statement execute function private.audit_log_immutable();

-- block hard deletes on business tables
create or replace function private.block_hard_delete() returns trigger
language plpgsql as $$
begin
  raise exception 'Hard delete is not allowed on %; set deleted_at instead', tg_table_name;
end $$;
create trigger orders_no_delete before delete on public.orders
  for each row execute function private.block_hard_delete();
create trigger order_lines_no_delete before delete on public.order_lines
  for each row execute function private.block_hard_delete();
create trigger orders_no_truncate before truncate on public.orders
  for each statement execute function private.block_hard_delete();
create trigger order_lines_no_truncate before truncate on public.order_lines
  for each statement execute function private.block_hard_delete();

-- stamp who/when, protect immutable columns
create or replace function private.stamp_row() returns trigger
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid();
begin
  if tg_op = 'INSERT' then
    new.created_at := now();
    new.created_by := coalesce(uid, new.created_by);
    new.updated_at := now();
    new.updated_by := coalesce(uid, new.created_by);
    new.deleted_at := null; new.deleted_by := null;
    if tg_table_name = 'orders' then
      new.erp_entered := false; new.erp_entered_at := null; new.erp_entered_by := null;
      if coalesce(new.salesperson_name, '') = '' then
        select full_name into new.salesperson_name from public.profiles where id = new.salesperson_id;
      end if;
    end if;
  else
    new.id := old.id;
    new.created_at := old.created_at;
    new.created_by := old.created_by;
    new.updated_at := now();
    new.updated_by := uid;
    if new.deleted_at is not null and old.deleted_at is null then
      new.deleted_by := uid;
    elsif new.deleted_at is null then
      new.deleted_by := null;
    else
      new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by;
    end if;
    if tg_table_name = 'orders' then
      new.order_no := old.order_no;
      if not private.is_admin() then
        new.salesperson_id := old.salesperson_id;
        new.erp_entered := old.erp_entered;
        new.erp_order_ref := old.erp_order_ref;
      end if;
      if new.erp_entered and not old.erp_entered then
        new.erp_entered_at := now(); new.erp_entered_by := uid;
      elsif not new.erp_entered then
        new.erp_entered_at := null; new.erp_entered_by := null;
      else
        new.erp_entered_at := old.erp_entered_at; new.erp_entered_by := old.erp_entered_by;
      end if;
    else
      new.order_id := old.order_id;
    end if;
  end if;
  return new;
end $$;
create trigger orders_stamp before insert or update on public.orders
  for each row execute function private.stamp_row();
create trigger order_lines_stamp before insert or update on public.order_lines
  for each row execute function private.stamp_row();

create or replace function private.write_audit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_action text;
  v_old jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) end;
  v_new jsonb := to_jsonb(new);
  v_fields text[];
  v_order_id uuid;
  v_order_no bigint;
begin
  if tg_op = 'INSERT' then
    v_action := 'INSERT';
  else
    select array_agg(k order by k) into v_fields
      from jsonb_object_keys(v_new) k
      where v_new->k is distinct from v_old->k and k not in ('updated_at','updated_by');
    if v_fields is null then return new; end if;  -- nothing really changed
    if new.deleted_at is not null and old.deleted_at is null then v_action := 'DELETE';
    elsif new.deleted_at is null and old.deleted_at is not null then v_action := 'RESTORE';
    elsif tg_table_name = 'orders' and new.erp_entered and not old.erp_entered then v_action := 'ERP_ENTERED';
    elsif tg_table_name = 'orders' and not new.erp_entered and old.erp_entered then v_action := 'ERP_UNMARKED';
    else v_action := 'UPDATE';
    end if;
  end if;
  if tg_table_name = 'orders' then
    v_order_id := new.id; v_order_no := new.order_no;
  else
    v_order_id := new.order_id;
    select order_no into v_order_no from public.orders where id = new.order_id;
  end if;
  insert into public.audit_log (changed_by, changed_by_email, table_name, record_id, order_id, order_no,
                                action, old_data, new_data, changed_fields)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), tg_table_name, new.id,
          v_order_id, v_order_no, v_action, v_old, v_new, v_fields);
  return new;
end $$;
create trigger orders_audit after insert or update on public.orders
  for each row execute function private.write_audit();
create trigger order_lines_audit after insert or update on public.order_lines
  for each row execute function private.write_audit();

-- ---------------------------------------------------------------- save_order RPC
-- Saves an order and its lines in one transaction (runs with the caller's RLS).
-- p_order: {id?, order_date, customer_name, notes}
-- p_lines: [{id?, product, quantity, unit, unit_price}] in display order.
-- Existing lines not present in p_lines are soft-deleted.
create or replace function public.save_order(p_order jsonb, p_lines jsonb)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  v_id uuid := nullif(p_order->>'id', '')::uuid;
  v_line jsonb;
  v_n int := 0;
  v_keep uuid[] := '{}';
  v_line_id uuid;
  v_rows int;
begin
  if not private.is_member() then raise exception 'Not authorized'; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'An order needs at least one line';
  end if;

  if v_id is null then
    insert into public.orders (order_date, customer_name, notes)
    values (coalesce(nullif(p_order->>'order_date','')::date, current_date),
            trim(p_order->>'customer_name'), coalesce(p_order->>'notes',''))
    returning id into v_id;
  else
    update public.orders set
      order_date = coalesce(nullif(p_order->>'order_date','')::date, order_date),
      customer_name = trim(p_order->>'customer_name'),
      notes = coalesce(p_order->>'notes','')
    where id = v_id and deleted_at is null;
    get diagnostics v_rows = row_count;
    if v_rows = 0 then raise exception 'Order not found or locked (already entered in ERP)'; end if;
  end if;

  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_n := v_n + 1;
    v_line_id := nullif(v_line->>'id','')::uuid;
    if v_line_id is null then
      insert into public.order_lines (order_id, line_no, product, quantity, unit, unit_price)
      values (v_id, v_n, trim(v_line->>'product'), (v_line->>'quantity')::numeric,
              trim(coalesce(v_line->>'unit','')), (v_line->>'unit_price')::numeric)
      returning id into v_line_id;
    else
      update public.order_lines set
        line_no = v_n, product = trim(v_line->>'product'),
        quantity = (v_line->>'quantity')::numeric, unit = trim(coalesce(v_line->>'unit','')),
        unit_price = (v_line->>'unit_price')::numeric
      where id = v_line_id and order_id = v_id and deleted_at is null;
      get diagnostics v_rows = row_count;
      if v_rows = 0 then raise exception 'Line % not found', v_line_id; end if;
    end if;
    v_keep := v_keep || v_line_id;
  end loop;

  update public.order_lines set deleted_at = now()
  where order_id = v_id and deleted_at is null and not (id = any(v_keep));
  return v_id;
end $$;
revoke execute on function public.save_order(jsonb, jsonb) from public, anon;
grant execute on function public.save_order(jsonb, jsonb) to authenticated;

-- ---------------------------------------------------------------- export view
create view public.order_export with (security_invoker = true) as
select o.order_no, o.order_date, o.customer_name, o.salesperson_name, o.notes,
       o.erp_entered, o.erp_order_ref, o.erp_entered_at,
       l.line_no, l.product, l.quantity, l.unit, l.unit_price, l.line_total,
       o.created_at, o.updated_at, o.id as order_id, l.id as line_id
from public.orders o
join public.order_lines l on l.order_id = o.id and l.deleted_at is null
where o.deleted_at is null;

revoke all on public.orders, public.order_lines, public.profiles, public.audit_log, public.order_export from anon;
