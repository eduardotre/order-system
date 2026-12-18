-- Salespeople may mark/unmark their own orders as entered in the ERP and set the ERP number.
-- While an order is marked, salespeople still cannot change its other fields or its lines.

drop policy "update own open or admin" on public.orders;
create policy "update own or admin" on public.orders for update to authenticated
  using ((select private.is_admin()) or (salesperson_id = (select auth.uid()) and deleted_at is null and (select private.is_member())))
  with check ((select private.is_admin()) or salesperson_id = (select auth.uid()));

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
        -- a salesperson cannot restore a deleted order
        if old.deleted_at is not null then new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by; end if;
        -- while the order is (or stays) marked as entered in ERP, only the ERP fields may change
        if old.erp_entered and new.erp_entered then
          new.order_date := old.order_date; new.customer_name := old.customer_name;
          new.notes := old.notes; new.salesperson_name := old.salesperson_name;
          new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by;
        end if;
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

-- save_order: refuse edits by salespeople to orders already marked as entered in ERP
do $do$
declare d text := pg_get_functiondef('public.save_order(jsonb,jsonb)'::regprocedure);
begin
  d := replace(d,
    '  else
    update public.orders set',
    '  else
    if not private.is_admin() and exists (select 1 from public.orders where id = v_id and erp_entered) then
      raise exception ''Pedido bloqueado: ya está capturado en ERP'';
    end if;
    update public.orders set');
  if position('Pedido bloqueado' in d) = 0 then raise exception 'save_order patch did not apply'; end if;
  execute d;
end $do$;
