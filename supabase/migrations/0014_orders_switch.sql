-- Admin on/off switch for order entry (it's only meant to be used while the ERP is down).
-- When off, salespeople can't create, edit or delete orders; they can still view and print them
-- and mark them as captured in ERP. Admins are not restricted.
create table public.app_settings (
  key text primary key,
  value jsonb not null,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id)
);
alter table public.app_settings enable row level security;
create policy "members read settings" on public.app_settings for select to authenticated
  using ((select private.is_member()));
create policy "admins update settings" on public.app_settings for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
revoke all on public.app_settings from anon;
revoke insert, delete, truncate on public.app_settings from authenticated;
insert into public.app_settings (key, value) values ('orders_enabled', 'true');

create or replace function private.stamp_setting() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.key := old.key; new.updated_at := now(); new.updated_by := auth.uid();
  return new;
end $$;
create trigger app_settings_stamp before update on public.app_settings
  for each row execute function private.stamp_setting();

create or replace function private.orders_enabled() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select value = 'true'::jsonb from public.app_settings where key = 'orders_enabled'), true)
$$;

create or replace function private.check_orders_enabled() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if private.is_admin() or private.orders_enabled() then return new; end if;
  -- Salespeople may still mark their orders as captured in ERP while entry is off.
  if tg_table_name = 'orders' and tg_op = 'UPDATE'
     and new.customer_name is not distinct from old.customer_name
     and new.notes is not distinct from old.notes
     and new.order_date is not distinct from old.order_date
     and new.delivery_method is not distinct from old.delivery_method
     and new.shipping_address is not distinct from old.shipping_address
     and new.deleted_at is not distinct from old.deleted_at then
    return new;
  end if;
  raise exception 'La captura de pedidos está desactivada por el administrador. Usa el ERP.';
end $$;
create trigger orders_enabled_check before insert or update on public.orders
  for each row execute function private.check_orders_enabled();
create trigger order_lines_enabled_check before insert or update on public.order_lines
  for each row execute function private.check_orders_enabled();
