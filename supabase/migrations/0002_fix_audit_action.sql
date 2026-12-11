-- plpgsql does not short-circuit AND, so order_lines updates hit new.erp_entered.
-- Compare through jsonb instead.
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
    if v_fields is null then return new; end if;
    if v_new->>'deleted_at' is not null and v_old->>'deleted_at' is null then v_action := 'DELETE';
    elsif v_new->>'deleted_at' is null and v_old->>'deleted_at' is not null then v_action := 'RESTORE';
    elsif tg_table_name = 'orders' and (v_new->>'erp_entered')::boolean and not (v_old->>'erp_entered')::boolean then v_action := 'ERP_ENTERED';
    elsif tg_table_name = 'orders' and not (v_new->>'erp_entered')::boolean and (v_old->>'erp_entered')::boolean then v_action := 'ERP_UNMARKED';
    else v_action := 'UPDATE';
    end if;
  end if;
  if tg_table_name = 'orders' then
    v_order_id := (v_new->>'id')::uuid; v_order_no := (v_new->>'order_no')::bigint;
  else
    v_order_id := (v_new->>'order_id')::uuid;
    select order_no into v_order_no from public.orders where id = v_order_id;
  end if;
  insert into public.audit_log (changed_by, changed_by_email, table_name, record_id, order_id, order_no,
                                action, old_data, new_data, changed_fields)
  values (auth.uid(), (select email from public.profiles where id = auth.uid()), tg_table_name, (v_new->>'id')::uuid,
          v_order_id, v_order_no, v_action, v_old, v_new, v_fields);
  return new;
end $$;
