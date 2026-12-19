-- Input hardening: strip control characters, trim, enforce sizes, and make the server
-- (not the browser) decide product names and salesperson names.

create or replace function private.clean_line(t text) returns text
language sql immutable set search_path = '' as $$
  select case when t is null then null
    else btrim(regexp_replace(regexp_replace(t, '[\r\n\t]+', ' ', 'g'), '[\x01-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g')) end
$$;
create or replace function private.clean_multiline(t text) returns text
language sql immutable set search_path = '' as $$
  select case when t is null then null
    else btrim(regexp_replace(replace(t, E'\r\n', E'\n'), '[\x01-\x08\x0B\x0C\x0E-\x1F\x7F\r]', '', 'g')) end
$$;

create or replace function private.sanitize_order() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.customer_name := private.clean_line(new.customer_name);
  new.notes := private.clean_multiline(new.notes);
  new.erp_order_ref := nullif(private.clean_line(new.erp_order_ref), '');
  if not private.is_admin() or coalesce(new.salesperson_name, '') = '' then
    select full_name into new.salesperson_name from public.profiles where id = new.salesperson_id;
  end if;
  new.salesperson_name := private.clean_line(new.salesperson_name);
  return new;
end $$;
create trigger orders_sanitize before insert or update on public.orders
  for each row execute function private.sanitize_order();

create or replace function private.sanitize_line() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  if tg_op = 'INSERT' and new.product_code is null then
    raise exception 'Cada partida necesita un SKU de la lista de productos';
  end if;
  if new.product_code is not null then
    select name into v_name from public.products where code = new.product_code;
    if v_name is null then raise exception 'SKU no válido: %', left(new.product_code, 60); end if;
    new.product := v_name;
  elsif tg_op = 'UPDATE' and new.product is distinct from old.product then
    new.product := old.product;  -- legacy free-text lines can't be renamed
  end if;
  return new;
end $$;
create trigger order_lines_sanitize before insert or update on public.order_lines
  for each row execute function private.sanitize_line();

create or replace function private.sanitize_profile() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.full_name := private.clean_line(new.full_name);
  new.email := lower(btrim(new.email));
  return new;
end $$;
create trigger profiles_sanitize before insert or update on public.profiles
  for each row execute function private.sanitize_profile();

alter table public.orders
  add constraint orders_customer_name_len check (length(customer_name) <= 200),
  add constraint orders_notes_len check (length(coalesce(notes, '')) <= 2000),
  add constraint orders_erp_order_ref_len check (length(coalesce(erp_order_ref, '')) <= 60),
  add constraint orders_salesperson_name_len check (length(coalesce(salesperson_name, '')) <= 120);
alter table public.order_lines
  add constraint order_lines_quantity_max check (quantity <= 10000000),
  add constraint order_lines_unit_price_max check (unit_price <= 100000000),
  add constraint order_lines_product_len check (length(product) <= 300);
alter table public.profiles
  add constraint profiles_full_name_len check (length(coalesce(full_name, '')) <= 120);
alter table public.products
  add constraint products_code_len check (length(code) between 1 and 60),
  add constraint products_name_len check (length(name) <= 300),
  add constraint products_category_len check (length(coalesce(category, '')) <= 100),
  add constraint products_prices_ok check (coalesce(price_kgs, 0) between 0 and 100000000 and coalesce(price_piezas, 0) between 0 and 100000000);

-- The export view is read-only.
revoke insert, update, delete on public.order_export from anon, authenticated;
