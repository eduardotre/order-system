-- Reference prices used to prefill the price on order lines.
-- price_kgs: price per KG; price_piezas: price per piece. Loaded via private.load_prices('code|kg|pz' lines).
alter table public.products add column price_kgs numeric(14,4), add column price_piezas numeric(14,4);
create or replace function private.load_prices(p text) returns int language plpgsql set search_path = '' as $$
declare l text; n int := 0;
begin
  foreach l in array string_to_array(p, E'\n') loop
    l := trim(l); if l = '' then continue; end if;
    update public.products set price_kgs = nullif(split_part(l,'|',2),'')::numeric, price_piezas = nullif(split_part(l,'|',3),'')::numeric
    where code = split_part(l,'|',1);
    if found then n := n + 1; end if;
  end loop;
  return n;
end $$;
revoke all on function private.load_prices(text) from public, anon, authenticated;
