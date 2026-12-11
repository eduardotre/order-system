-- Spanish error messages in save_order
do $do$
declare d text := pg_get_functiondef('public.save_order(jsonb,jsonb)'::regprocedure);
begin
  d := replace(d, '''Not authorized''', '''No autorizado''');
  d := replace(d, '''An order needs at least one line''', '''El pedido necesita al menos una partida''');
  d := replace(d, '''Order not found or locked (already entered in ERP)''', '''Pedido no encontrado o bloqueado (ya capturado en ERP)''');
  d := replace(d, '''Line %: pick a product from the list''', '''Partida %: elige un SKU de la lista''');
  d := replace(d, '''Line % not found''', '''Partida % no encontrada''');
  execute d;
end $do$;
