-- Quotes (cotizaciones): salespeople capture quotes with the same lines as an order,
-- and a quote can be converted into an order in one step.
-- Same rules as orders: soft deletes only, every change goes to audit_log,
-- salespeople see and edit only their own quotes. A converted quote is frozen.

-- ---------------------------------------------------------------- tables
create table public.quotes (
  id                 uuid primary key default gen_random_uuid(),
  quote_no           bigint generated always as identity (start with 1) unique,
  quote_date         date not null default current_date,
  valid_until        date,
  customer_name      text not null check (length(trim(customer_name)) > 0),
  salesperson_id     uuid not null default auth.uid() references public.profiles(id),
  salesperson_name   text not null default '',
  notes              text not null default '',
  delivery_method    text not null default 'RECOGE',
  shipping_address   text,
  converted_order_id uuid unique references public.orders(id),
  converted_at       timestamptz,
  converted_by       uuid references public.profiles(id),
  created_at         timestamptz not null default now(),
  created_by         uuid not null default auth.uid() references public.profiles(id),
  updated_at         timestamptz not null default now(),
  updated_by         uuid references public.profiles(id),
  deleted_at         timestamptz,
  deleted_by         uuid references public.profiles(id)
);
alter table public.quotes
  add constraint quotes_delivery_method_check check (delivery_method in ('RECOGE', 'ENVIO')),
  add constraint quotes_shipping_address_len check (length(coalesce(shipping_address, '')) <= 500),
  add constraint quotes_shipping_address_required check (delivery_method <> 'ENVIO' or length(coalesce(shipping_address, '')) > 0),
  add constraint quotes_customer_name_len check (length(customer_name) <= 200),
  add constraint quotes_notes_len check (length(coalesce(notes, '')) <= 2000),
  add constraint quotes_salesperson_name_len check (length(coalesce(salesperson_name, '')) <= 120);
create index on public.quotes (quote_date);
create index on public.quotes (salesperson_id);
alter table public.quotes enable row level security;

create table public.quote_lines (
  id           uuid primary key default gen_random_uuid(),
  quote_id     uuid not null references public.quotes(id) on delete restrict,
  line_no      integer not null,
  product_code text references public.products(code),
  product      text not null check (length(trim(product)) > 0),
  quantity     numeric(14,4) not null check (quantity > 0),
  unit         text not null default '' check (unit in ('KGS','PIEZAS')),
  unit_price   numeric(14,4) not null check (unit_price >= 0),
  line_total   numeric(18,4) generated always as (round(quantity * unit_price, 4)) stored,
  created_at   timestamptz not null default now(),
  created_by   uuid not null default auth.uid() references public.profiles(id),
  updated_at   timestamptz not null default now(),
  updated_by   uuid references public.profiles(id),
  deleted_at   timestamptz,
  deleted_by   uuid references public.profiles(id)
);
alter table public.quote_lines
  add constraint quote_lines_quantity_max check (quantity <= 10000000),
  add constraint quote_lines_unit_price_max check (unit_price <= 100000000),
  add constraint quote_lines_product_len check (length(product) <= 300);
create index on public.quote_lines (quote_id);
alter table public.quote_lines enable row level security;

-- ---------------------------------------------------------------- RLS
create policy "read own or admin" on public.quotes for select to authenticated
  using ((select private.is_admin()) or (salesperson_id = (select auth.uid()) and (select private.is_member())));
create policy "insert own" on public.quotes for insert to authenticated
  with check ((select private.is_member()) and salesperson_id = (select auth.uid()) and created_by = (select auth.uid()));
create policy "update own or admin" on public.quotes for update to authenticated
  using ((select private.is_admin()) or (salesperson_id = (select auth.uid()) and deleted_at is null and (select private.is_member())))
  with check ((select private.is_admin()) or salesperson_id = (select auth.uid()));

create policy "read lines of visible quotes" on public.quote_lines for select to authenticated
  using (exists (select 1 from public.quotes q where q.id = quote_id));
create policy "insert lines on editable quotes" on public.quote_lines for insert to authenticated
  with check ((select private.is_member()) and created_by = (select auth.uid()) and exists (
    select 1 from public.quotes q where q.id = quote_id and q.deleted_at is null and q.converted_order_id is null
      and ((select private.is_admin()) or q.salesperson_id = (select auth.uid()))));
create policy "update lines on editable quotes" on public.quote_lines for update to authenticated
  using (exists (
    select 1 from public.quotes q where q.id = quote_id and q.deleted_at is null and q.converted_order_id is null
      and ((select private.is_admin()) or q.salesperson_id = (select auth.uid()))));
-- no DELETE policies: deletes are soft (deleted_at)

revoke all on public.quotes, public.quote_lines from anon;

create trigger quotes_no_delete before delete on public.quotes
  for each row execute function private.block_hard_delete();
create trigger quote_lines_no_delete before delete on public.quote_lines
  for each row execute function private.block_hard_delete();
create trigger quotes_no_truncate before truncate on public.quotes
  for each statement execute function private.block_hard_delete();
create trigger quote_lines_no_truncate before truncate on public.quote_lines
  for each statement execute function private.block_hard_delete();

-- ---------------------------------------------------------------- input cleanup (same as orders, 0011/0012)
create or replace function private.sanitize_quote() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.customer_name := private.clean_line(new.customer_name);
  new.notes := private.clean_multiline(new.notes);
  new.delivery_method := upper(coalesce(nullif(btrim(new.delivery_method), ''), 'RECOGE'));
  new.shipping_address := case when new.delivery_method = 'ENVIO'
    then nullif(private.clean_multiline(new.shipping_address), '') else null end;
  if not private.is_admin() or coalesce(new.salesperson_name, '') = '' then
    select full_name into new.salesperson_name from public.profiles where id = new.salesperson_id;
  end if;
  new.salesperson_name := private.clean_line(new.salesperson_name);
  return new;
end $$;
-- before-triggers fire in name order: *_sanitize runs before *_stamp
create trigger quotes_sanitize before insert or update on public.quotes
  for each row execute function private.sanitize_quote();
create trigger quote_lines_sanitize before insert or update on public.quote_lines
  for each row execute function private.sanitize_line();

-- ---------------------------------------------------------------- stamp who/when
create or replace function private.stamp_quote_row() returns trigger
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid();
begin
  if tg_op = 'INSERT' then
    new.created_at := now();
    new.created_by := coalesce(uid, new.created_by);
    new.updated_at := now();
    new.updated_by := coalesce(uid, new.created_by);
    new.deleted_at := null; new.deleted_by := null;
    if tg_table_name = 'quotes' then
      new.converted_order_id := null; new.converted_at := null; new.converted_by := null;
      if coalesce(new.salesperson_name, '') = '' then
        select full_name into new.salesperson_name from public.profiles where id = new.salesperson_id;
      end if;
    end if;
    return new;
  end if;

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

  if tg_table_name = 'quotes' then
    new.quote_no := old.quote_no;
    if not private.is_admin() then
      new.salesperson_id := old.salesperson_id;
      if old.deleted_at is not null then new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by; end if;
    end if;
    if old.converted_order_id is not null then
      -- a converted quote is frozen; only an admin may still delete or restore it
      new.quote_date := old.quote_date; new.valid_until := old.valid_until;
      new.customer_name := old.customer_name; new.notes := old.notes;
      new.delivery_method := old.delivery_method; new.shipping_address := old.shipping_address;
      new.salesperson_id := old.salesperson_id; new.salesperson_name := old.salesperson_name;
      new.converted_order_id := old.converted_order_id;
      new.converted_at := old.converted_at; new.converted_by := old.converted_by;
      if not private.is_admin() then new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by; end if;
    elsif new.converted_order_id is not null then
      new.converted_at := now(); new.converted_by := uid;
    else
      new.converted_at := null; new.converted_by := null;
    end if;
  else
    new.quote_id := old.quote_id;
  end if;
  return new;
end $$;
create trigger quotes_stamp before insert or update on public.quotes
  for each row execute function private.stamp_quote_row();
create trigger quote_lines_stamp before insert or update on public.quote_lines
  for each row execute function private.stamp_quote_row();

-- ---------------------------------------------------------------- audit
alter table public.audit_log add column quote_id uuid, add column quote_no bigint;
create index on public.audit_log (quote_id, changed_at);
alter table public.audit_log drop constraint audit_log_action_check;
alter table public.audit_log add constraint audit_log_action_check
  check (action in ('INSERT','UPDATE','DELETE','RESTORE','ERP_ENTERED','ERP_UNMARKED','CONVERTED'));

drop policy "admins read audit, users read own order audit" on public.audit_log;
create policy "admins read audit, users read own order and quote audit" on public.audit_log for select to authenticated
  using ((select private.is_admin())
         or exists (select 1 from public.orders o where o.id = order_id)
         or exists (select 1 from public.quotes q where q.id = quote_id));

-- CONVERTED rows carry both the quote and the new order, so they show in both histories.
create or replace function private.write_quote_audit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_action text;
  v_old jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) end;
  v_new jsonb := to_jsonb(new);
  v_fields text[];
  v_quote_id uuid;
  v_quote_no bigint;
  v_order_id uuid;
  v_order_no bigint;
begin
  if tg_op = 'INSERT' then
    v_action := 'INSERT';
  else
    select array_agg(k order by k) into v_fields
      from jsonb_object_keys(v_new) k
      where v_new->k is distinct from v_old->k and k not in ('updated_at','updated_by');
    if v_fields is null then return new; end if;
    if v_new->>'deleted_at' is not null and v_old->>'deleted_at' is null then v_action := 'DELETE';
    elsif v_new->>'deleted_at' is null and v_old->>'deleted_at' is not null then v_action := 'RESTORE';
    elsif tg_table_name = 'quotes' and v_new->>'converted_order_id' is not null and v_old->>'converted_order_id' is null then
      v_action := 'CONVERTED';
      v_order_id := (v_new->>'converted_order_id')::uuid;
      select order_no into v_order_no from public.orders where id = v_order_id;
    else v_action := 'UPDATE';
    end if;
  end if;
  if tg_table_name = 'quotes' then
    v_quote_id := (v_new->>'id')::uuid; v_quote_no := (v_new->>'quote_no')::bigint;
  else
    v_quote_id := (v_new->>'quote_id')::uuid;
    select quote_no into v_quote_no from public.quotes where id = v_quote_id;
  end if;
  insert into public.audit_log (changed_by, changed_by_email, table_name, record_id, quote_id, quote_no,
                                order_id, order_no, action, old_data, new_data, changed_fields)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), tg_table_name, (v_new->>'id')::uuid,
          v_quote_id, v_quote_no, v_order_id, v_order_no, v_action, v_old, v_new, v_fields);
  return new;
end $$;
create trigger quotes_audit after insert or update on public.quotes
  for each row execute function private.write_quote_audit();
create trigger quote_lines_audit after insert or update on public.quote_lines
  for each row execute function private.write_quote_audit();

-- ---------------------------------------------------------------- save_quote RPC
-- p_quote: {id?, quote_date, valid_until, customer_name, notes, delivery_method, shipping_address}
-- p_lines: [{id?, product_code, quantity, unit, unit_price}] in display order.
create or replace function public.save_quote(p_quote jsonb, p_lines jsonb)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  v_id uuid := nullif(p_quote->>'id', '')::uuid;
  v_line jsonb;
  v_n int := 0;
  v_keep uuid[] := '{}';
  v_line_id uuid;
  v_rows int;
  v_code text;
  v_name text;
begin
  if not private.is_member() then raise exception 'No autorizado'; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'La cotización necesita al menos una partida';
  end if;

  if v_id is null then
    insert into public.quotes (quote_date, valid_until, customer_name, notes, delivery_method, shipping_address)
    values (coalesce(nullif(p_quote->>'quote_date','')::date, current_date),
            nullif(p_quote->>'valid_until','')::date,
            trim(p_quote->>'customer_name'), coalesce(p_quote->>'notes',''),
            coalesce(nullif(p_quote->>'delivery_method',''), 'RECOGE'), p_quote->>'shipping_address')
    returning id into v_id;
  else
    if exists (select 1 from public.quotes where id = v_id and converted_order_id is not null) then
      raise exception 'Cotización bloqueada: ya se convirtió en pedido';
    end if;
    update public.quotes set
      quote_date = coalesce(nullif(p_quote->>'quote_date','')::date, quote_date),
      valid_until = nullif(p_quote->>'valid_until','')::date,
      customer_name = trim(p_quote->>'customer_name'),
      notes = coalesce(p_quote->>'notes',''),
      delivery_method = coalesce(nullif(p_quote->>'delivery_method',''), 'RECOGE'),
      shipping_address = p_quote->>'shipping_address'
    where id = v_id and deleted_at is null;
    get diagnostics v_rows = row_count;
    if v_rows = 0 then raise exception 'Cotización no encontrada'; end if;
  end if;

  for v_line in select * from jsonb_array_elements(p_lines) loop
    v_n := v_n + 1;
    v_code := nullif(trim(v_line->>'product_code'), '');
    v_name := null;
    select name into v_name from public.products where code = v_code;
    if v_name is null then raise exception 'Partida %: elige un SKU de la lista', v_n; end if;
    v_line_id := nullif(v_line->>'id','')::uuid;
    if v_line_id is null then
      insert into public.quote_lines (quote_id, line_no, product_code, product, quantity, unit, unit_price)
      values (v_id, v_n, v_code, v_name, (v_line->>'quantity')::numeric,
              trim(coalesce(v_line->>'unit','')), (v_line->>'unit_price')::numeric)
      returning id into v_line_id;
    else
      update public.quote_lines set
        line_no = v_n, product_code = v_code, product = v_name,
        quantity = (v_line->>'quantity')::numeric, unit = trim(coalesce(v_line->>'unit','')),
        unit_price = (v_line->>'unit_price')::numeric
      where id = v_line_id and quote_id = v_id and deleted_at is null;
      get diagnostics v_rows = row_count;
      if v_rows = 0 then raise exception 'Partida % no encontrada', v_line_id; end if;
    end if;
    v_keep := v_keep || v_line_id;
  end loop;

  update public.quote_lines set deleted_at = now()
  where quote_id = v_id and deleted_at is null and not (id = any(v_keep));
  return v_id;
end $$;
revoke execute on function public.save_quote(jsonb, jsonb) from public, anon;
grant execute on function public.save_quote(jsonb, jsonb) to authenticated;

-- ---------------------------------------------------------------- convert_quote RPC
-- Creates an order from the quote's current lines (through save_order, so the order is
-- validated and audited like any other), then links the quote to it. Returns the order id.
-- The order is dated today and belongs to the quote's salesperson.
create or replace function public.convert_quote(p_quote_id uuid)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  q public.quotes;
  v_lines jsonb;
  v_order uuid;
begin
  if not private.is_member() then raise exception 'No autorizado'; end if;
  select * into q from public.quotes where id = p_quote_id and deleted_at is null for update;
  if not found then raise exception 'Cotización no encontrada'; end if;
  if q.converted_order_id is not null then
    raise exception 'La cotización #% ya se convirtió en el pedido #%', q.quote_no,
      (select order_no from public.orders where id = q.converted_order_id);
  end if;

  select jsonb_agg(jsonb_build_object('product_code', l.product_code, 'quantity', l.quantity,
                                      'unit', l.unit, 'unit_price', l.unit_price) order by l.line_no)
    into v_lines
    from public.quote_lines l where l.quote_id = q.id and l.deleted_at is null;
  if v_lines is null then raise exception 'La cotización no tiene partidas'; end if;

  v_order := public.save_order(
    jsonb_build_object('order_date', current_date, 'customer_name', q.customer_name,
                       'delivery_method', q.delivery_method, 'shipping_address', q.shipping_address,
                       'notes', concat_ws(E'\n', nullif(q.notes, ''), 'Cotización #' || q.quote_no)),
    v_lines);

  -- an admin converting someone else's quote: the order stays with that salesperson
  if q.salesperson_id <> auth.uid() then
    update public.orders set salesperson_id = q.salesperson_id, salesperson_name = q.salesperson_name
    where id = v_order;
  end if;

  update public.quotes set converted_order_id = v_order where id = q.id;
  return v_order;
end $$;
revoke execute on function public.convert_quote(uuid) from public, anon;
grant execute on function public.convert_quote(uuid) to authenticated;
