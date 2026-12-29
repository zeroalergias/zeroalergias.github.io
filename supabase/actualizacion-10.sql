-- ==========================================================================
-- ZeroAlergias · actualización 10 (cocina puede avisar de que un plato pedido lleva el alérgeno)
-- Supabase → SQL Editor → New query → pega esto → Run. Se puede ejecutar más de una vez.
-- Antes hay que haber ejecutado la 8 y la 9. No borra restaurantes, platos, cuentas ni avisos.
-- ==========================================================================
alter table public.kitchen_notices drop constraint if exists kitchen_notices_reply_check;
alter table public.kitchen_notices add constraint kitchen_notices_reply_check check (reply in ('pulgar','ok','recibido','ojo'));
