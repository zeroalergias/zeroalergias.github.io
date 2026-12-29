-- ==========================================================================
-- ZeroAlergias · actualización 9 (qué ha pedido la mesa, en los avisos a cocina)
-- Supabase → SQL Editor → New query → pega esto → Run. Se puede ejecutar más de una vez.
-- Antes hay que haber ejecutado la 8. No borra restaurantes, platos, cuentas ni avisos.
-- ==========================================================================
-- dishes: lo que dice haber pedido, tal como estaba marcado al enviarlo:
-- [{"n":"Merluza","c":[suyos que contiene],"t":[suyos en trazas],"rev":revisado}]
alter table public.kitchen_notices add column if not exists dishes jsonb not null default '[]';
drop function if exists public.send_notice(uuid,int,text[],boolean);   -- la de antes, sin platos
drop function if exists public.notice_status(uuid);

-- Cliente: enviar un aviso. Con límite, para que nadie pueda inundar una cocina.
-- Los platos llegan como identificadores y el nombre lo pone la base de datos: nadie puede mandar texto libre.
create or replace function public.send_notice(rid uuid, mesa int, alg text[], trazas boolean, platos uuid[] default '{}') returns uuid
language plpgsql security definer set search_path = '' as $$
declare n int; nid uuid; a text[]; p uuid[]; ped jsonb;
begin
  perform public.purge_notices();
  select r.tables into n from public.restaurants r where r.id = rid;
  if n is null then raise exception 'aviso_apagado'; end if;
  if mesa is null or mesa < 1 or mesa > n then raise exception 'aviso_mesa'; end if;
  select array_agg(distinct x) into a from unnest(alg) x;
  if a is null or not public.valid_allergens(a) then raise exception 'aviso_alergenos'; end if;
  if (select count(*) from public.kitchen_notices k where k.restaurant_id = rid and k.created_at > now() - interval '10 minutes') >= 60
  or (select count(*) from public.kitchen_notices k where k.restaurant_id = rid and k.table_no = mesa and k.created_at > now() - interval '10 minutes') >= 10
  then raise exception 'aviso_limite'; end if;
  select coalesce(array_agg(distinct x), '{}') into p from unnest(platos) x;
  if cardinality(p) > 30 then raise exception 'aviso_plato'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('n', d.name, 'rev', d.reviewed,
      'c', (select coalesce(jsonb_agg(x), '[]'::jsonb) from unnest(d.contains) x where x = any (a)),
      't', (select coalesce(jsonb_agg(x), '[]'::jsonb) from unnest(d.traces) x where x = any (a) and x <> all (d.contains))
    ) order by d.position, d.created_at), '[]'::jsonb) into ped
  from public.dishes d where d.id = any (p) and d.restaurant_id = rid and d.on_today;
  if jsonb_array_length(ped) <> cardinality(p) then raise exception 'aviso_plato'; end if;   -- han quitado alguno del menú
  insert into public.kitchen_notices (restaurant_id, table_no, allergens, traces, dishes)
  values (rid, mesa, a, coalesce(trazas, false), ped) returning id into nid;
  return nid;
end $$;

-- Cliente: cómo va su aviso, y retirarlo
create or replace function public.notice_status(nid uuid)
returns table (table_no smallint, allergens text[], traces boolean, created_at timestamptz, seen_at timestamptz, reply text, dishes jsonb)
language sql stable security definer set search_path = '' as $$
  select k.table_no, k.allergens, k.traces, k.created_at, k.seen_at, k.reply, k.dishes
  from public.kitchen_notices k where k.id = nid and k.created_at > now() - interval '24 hours';
$$;

revoke all on function public.send_notice(uuid,int,text[],boolean,uuid[]), public.notice_status(uuid) from public, anon, authenticated;
grant execute on function public.send_notice(uuid,int,text[],boolean,uuid[]), public.notice_status(uuid) to anon, authenticated;
notify pgrst, 'reload schema';
