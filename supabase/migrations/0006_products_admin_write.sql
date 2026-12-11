create policy "admins insert products" on public.products for insert to authenticated
  with check ((select private.is_admin()));
create policy "admins update products" on public.products for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
grant select, insert, update on public.products to authenticated;
