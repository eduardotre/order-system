-- Manual SKUs not in the price list. The Excel import only upserts codes present in the file,
-- so these are never touched by later imports.
insert into public.products (code, name, category, erp_unit, active)
values ('MANIOBRAS','MANIOBRAS','OTROS','PIEZA',true), ('VARIOS','VARIOS','OTROS','PIEZA',true)
on conflict (code) do update set active = true;
