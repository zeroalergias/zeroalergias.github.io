-- ==========================================================================
-- ZeroAlergias · actualización 8 (mesas y avisos de alergia a cocina)
-- Supabase → SQL Editor → New query → pega esto → Run. Se puede ejecutar más de una vez.
-- No cambia restaurantes, platos, cuentas ni notas: solo añade las mesas y los avisos.
-- Después ejecuta la 9. Si ya has ejecutado la 9, no vuelvas a ejecutar esta.
-- ==========================================================================
-- tables: cuántas mesas tiene el local (vacío = no usa los avisos a cocina)
alter table public.restaurants add column if not exists tables smallint check (tables between 1 and 200);
grant select (tables) on public.restaurants to anon;

-- Avisos del cliente a cocina: mesa, alérgenos y si tolera trazas. Sin nombre ni cuenta.
-- El "id" es secreto: solo lo conocen el móvil que lo envió y el restaurante.
-- Nadie escribe aquí directamente: todo pasa por las funciones de abajo.
create table if not exists public.kitchen_notices (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  table_no      smallint not null,
  allergens     text[] not null check (cardinality(allergens) between 1 and 14 and public.valid_allergens(allergens)),
  traces        boolean not null default false,        -- true = tolera trazas
  created_at    timestamptz not null default now(),
  seen_at       timestamptz,                           -- cuándo salió en la pantalla de cocina
  reply         text check (reply in ('pulgar','ok','recibido')),
  replied_at    timestamptz
);
create index if not exists kitchen_notices_idx on public.kitchen_notices(restaurant_id, created_at desc);
create index if not exists kitchen_notices_old_idx on public.kitchen_notices(created_at);

alter table public.kitchen_notices enable row level security;
revoke all on public.kitchen_notices from anon, authenticated;
grant select on public.kitchen_notices to authenticated;      -- hace falta para el tiempo real
drop policy if exists "avisos: solo los lee el dueño" on public.kitchen_notices;
create policy "avisos: solo los lee el dueño" on public.kitchen_notices for select
  using (created_at > now() - interval '24 hours'
    and exists (select 1 from public.restaurants r where r.id = restaurant_id and r.owner = auth.uid()));

-- Son datos de salud: pasadas 24 horas se borran (cada vez que alguien envía un aviso o cocina los mira)
create or replace function public.purge_notices() returns void
language sql security definer set search_path = '' as $$
  delete from public.kitchen_notices where created_at < now() - interval '24 hours';
$$;

-- Cliente: enviar un aviso. Con límite, para que nadie pueda inundar una cocina.
create or replace function public.send_notice(rid uuid, mesa int, alg text[], trazas boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare n int; nid uuid; a text[];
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
  insert into public.kitchen_notices (restaurant_id, table_no, allergens, traces)
  values (rid, mesa, a, coalesce(trazas, false)) returning id into nid;
  return nid;
end $$;

-- Cliente: cómo va su aviso, y retirarlo
create or replace function public.notice_status(nid uuid)
returns table (table_no smallint, allergens text[], traces boolean, created_at timestamptz, seen_at timestamptz, reply text)
language sql stable security definer set search_path = '' as $$
  select k.table_no, k.allergens, k.traces, k.created_at, k.seen_at, k.reply
  from public.kitchen_notices k where k.id = nid and k.created_at > now() - interval '24 hours';
$$;
create or replace function public.withdraw_notice(nid uuid) returns void
language sql security definer set search_path = '' as $$
  delete from public.kitchen_notices where id = nid;
$$;

-- Cocina: ver sus avisos, apuntar que han salido en pantalla y contestar
create or replace function public.my_notices() returns setof public.kitchen_notices
language plpgsql security definer set search_path = '' as $$
begin
  perform public.purge_notices();
  return query select k.* from public.kitchen_notices k join public.restaurants r on r.id = k.restaurant_id
    where r.owner = auth.uid() order by (k.reply is null) desc, k.created_at desc limit 200;
end $$;
create or replace function public.notices_seen(ids uuid[]) returns void
language sql security definer set search_path = '' as $$
  update public.kitchen_notices k set seen_at = now() from public.restaurants r
  where k.id = any (ids) and k.seen_at is null and r.id = k.restaurant_id and r.owner = auth.uid();
$$;
create or replace function public.reply_notice(nid uuid, r text) returns void
language sql security definer set search_path = '' as $$
  update public.kitchen_notices k set reply = reply_notice.r, replied_at = now(), seen_at = coalesce(k.seen_at, now())
  from public.restaurants x
  where k.id = nid and k.reply is null and x.id = k.restaurant_id and x.owner = auth.uid();
$$;

revoke all on function public.purge_notices() from public, anon, authenticated;
revoke all on function public.send_notice(uuid,int,text[],boolean), public.notice_status(uuid), public.withdraw_notice(uuid),
  public.my_notices(), public.notices_seen(uuid[]), public.reply_notice(uuid,text) from public, anon, authenticated;
grant execute on function public.send_notice(uuid,int,text[],boolean), public.notice_status(uuid), public.withdraw_notice(uuid) to anon, authenticated;
grant execute on function public.my_notices(), public.notices_seen(uuid[]), public.reply_notice(uuid,text) to authenticated;

-- Tiempo real: a cocina le llegan al momento
do $$ begin
  alter publication supabase_realtime add table public.kitchen_notices;
exception when duplicate_object then null; end $$;
