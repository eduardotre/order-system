-- Pickup or delivery per order, with a shipping address when it's delivered.
alter table public.orders
  add column delivery_method text not null default 'RECOGE',
  add column shipping_address text,
  add constraint orders_delivery_method_check check (delivery_method in ('RECOGE', 'ENVIO')),
  add constraint orders_shipping_address_len check (length(coalesce(shipping_address, '')) <= 500),
  add constraint orders_shipping_address_required check (delivery_method <> 'ENVIO' or length(coalesce(shipping_address, '')) > 0);

create or replace function private.sanitize_order() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.customer_name := private.clean_line(new.customer_name);
  new.notes := private.clean_multiline(new.notes);
  new.erp_order_ref := nullif(private.clean_line(new.erp_order_ref), '');
  new.delivery_method := upper(coalesce(nullif(btrim(new.delivery_method), ''), 'RECOGE'));
  new.shipping_address := case when new.delivery_method = 'ENVIO'
    then nullif(private.clean_multiline(new.shipping_address), '') else null end;
  if not private.is_admin() or coalesce(new.salesperson_name, '') = '' then
    select full_name into new.salesperson_name from public.profiles where id = new.salesperson_id;
  end if;
  new.salesperson_name := private.clean_line(new.salesperson_name);
  return new;
end $$;

-- save_order: accept delivery_method and shipping_address; ERP-locked orders keep them unchanged for salespeople.
do $do$
declare d text;
begin
  d := pg_get_functiondef('public.save_order(jsonb,jsonb)'::regprocedure);
  d := replace(d, 'insert into public.orders (order_date, customer_name, notes)',
                  'insert into public.orders (order_date, customer_name, notes, delivery_method, shipping_address)');
  d := replace(d, E'trim(p_order->>''customer_name''), coalesce(p_order->>''notes'',''''))',
                  E'trim(p_order->>''customer_name''), coalesce(p_order->>''notes'',''''),\n            coalesce(nullif(p_order->>''delivery_method'',''''), ''RECOGE''), p_order->>''shipping_address'')');
  d := replace(d, E'notes = coalesce(p_order->>''notes'','''')\n',
                  E'notes = coalesce(p_order->>''notes'',''''),\n      delivery_method = coalesce(nullif(p_order->>''delivery_method'',''''), ''RECOGE''),\n      shipping_address = p_order->>''shipping_address''\n');
  if position('shipping_address = p_order' in d) = 0 or position('delivery_method, shipping_address)' in d) = 0
     or position(E'''RECOGE''), p_order->>''shipping_address'')' in d) = 0 then
    raise exception 'save_order patch did not apply';
  end if;
  execute d;

  d := pg_get_functiondef('private.stamp_row()'::regprocedure);
  d := replace(d, 'new.notes := old.notes; new.salesperson_name := old.salesperson_name;',
                  'new.notes := old.notes; new.salesperson_name := old.salesperson_name;
          new.delivery_method := old.delivery_method; new.shipping_address := old.shipping_address;');
  if position('new.shipping_address := old.shipping_address' in d) = 0 then raise exception 'stamp_row patch did not apply'; end if;
  execute d;
end $do$;
