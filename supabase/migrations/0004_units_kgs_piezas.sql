alter table public.order_lines add constraint order_lines_unit_check check (unit in ('KGS','PIEZAS'));
