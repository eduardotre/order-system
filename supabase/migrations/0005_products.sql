-- Product catalog from preciotemporal.xlsx (prices intentionally not imported)
create table public.products (
  code      text primary key,
  name      text not null,
  category  text not null default '',
  erp_unit  text not null default '',
  active    boolean not null default true
);
alter table public.products enable row level security;
create policy "members read products" on public.products for select to authenticated
  using ((select private.is_member()));
revoke all on public.products from anon;

-- data loaded by 0006_products_data.sql

alter table public.order_lines add column product_code text references public.products(code);
create index on public.order_lines (product_code);

create or replace function public.save_order(p_order jsonb, p_lines jsonb)
returns uuid language plpgsql security invoker set search_path = '' as $$
declare
  v_id uuid := nullif(p_order->>'id', '')::uuid;
  v_line jsonb;
  v_n int := 0;
  v_keep uuid[] := '{}';
  v_line_id uuid;
  v_rows int;
  v_code text;
  v_name text;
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
    v_code := nullif(trim(v_line->>'product_code'), '');
    v_name := null;
    select name into v_name from public.products where code = v_code;
    if v_name is null then raise exception 'Line %: pick a product from the list', v_n; end if;
    v_line_id := nullif(v_line->>'id','')::uuid;
    if v_line_id is null then
      insert into public.order_lines (order_id, line_no, product_code, product, quantity, unit, unit_price)
      values (v_id, v_n, v_code, v_name, (v_line->>'quantity')::numeric,
              trim(coalesce(v_line->>'unit','')), (v_line->>'unit_price')::numeric)
      returning id into v_line_id;
    else
      update public.order_lines set
        line_no = v_n, product_code = v_code, product = v_name,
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
