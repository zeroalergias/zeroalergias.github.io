-- ==========================================================================
-- MenúSeguro · esquema de base de datos para Supabase
-- Cómo usarlo: Supabase → SQL Editor → New query → pega todo esto → Run.
-- Se puede ejecutar más de una vez sin romper nada.
-- ==========================================================================

-- ---------- Restaurantes (una fila por cuenta de restaurante) ----------
create table if not exists public.restaurants (
  id              uuid primary key default gen_random_uuid(),
  owner           uuid not null unique references auth.users(id) on delete cascade,
  name            text not null check (char_length(name) between 1 and 80),
  price           text default '' check (char_length(price) <= 20),
  menu_date       date not null default current_date,      -- día del menú publicado
  menu_updated_at timestamptz not null default now(),
  created_at      timestamptz not null default now()
);

-- ---------- Platos (la "biblioteca" de cada restaurante) ----------
create table if not exists public.dishes (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  name          text not null default '' check (char_length(name) <= 120),
  course        text not null check (char_length(course) between 1 and 12),  -- menú del día: 1, 2, P (primero, segundo, postre); carta: id de la sección
  contains      text[] not null default '{}',                     -- alérgenos que contiene
  traces        text[] not null default '{}',                     -- puede contener trazas
  on_today      boolean not null default true,                    -- se sirve en el menú de hoy
  position      int not null default 0,
  created_at    timestamptz not null default now()
);
create index if not exists dishes_restaurant_idx on public.dishes(restaurant_id);

-- Solo se aceptan los 14 alérgenos oficiales
create or replace function public.valid_allergens(a text[]) returns boolean
language sql immutable as $$
  select a <@ array['gluten','crust','huevo','pescado','cacahuete','soja','lacteos',
                    'frutos','apio','mostaza','sesamo','sulfitos','altramuces','moluscos']
$$;
alter table public.dishes drop constraint if exists dishes_allergens_ok;
alter table public.dishes add constraint dishes_allergens_ok
  check (public.valid_allergens(contains) and public.valid_allergens(traces));

-- ---------- Perfiles de clientes alérgicos (privados) ----------
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 60),
  allergens  text[] not null default '{}' check (public.valid_allergens(allergens)),
  traces     boolean not null default false,       -- true = tolera trazas
  updated_at timestamptz not null default now()
);

-- ---------- Añadidos (versión 2): platos revisados y aceptaciones ----------
-- reviewed: el restaurante ha confirmado los alérgenos de ese plato.
--           Si no, el cliente lo ve aparte, como "Sin revisar".
alter table public.dishes      add column if not exists reviewed boolean not null default false;
-- Cuándo aceptó el restaurante las condiciones de uso
alter table public.restaurants add column if not exists terms_accepted_at timestamptz;
-- Cuándo dio el cliente su consentimiento para guardar sus alergias (dato de salud, RGPD art. 9)
alter table public.profiles    add column if not exists consent_at timestamptz;

-- ---------- Añadido (versión 4): tipo de restaurante ----------
-- kind: 'dia' = menú del día (cambia cada día) · 'carta' = carta fija (siempre la misma).
-- Vacío en restaurantes antiguos: la app se lo pregunta al entrar.
alter table public.restaurants add column if not exists kind text check (kind in ('dia','carta'));
-- sections: secciones de la carta que pone el restaurante, [{"id":"…","n":"Carnes"}, …].
-- Vacío = Entrantes, Principales y Postres. Cada plato guarda en "course" el id de su sección.
alter table public.restaurants add column if not exists sections jsonb
  check (sections is null or (jsonb_typeof(sections) = 'array' and jsonb_array_length(sections) <= 30));
alter table public.dishes drop constraint if exists dishes_course_check;
alter table public.dishes add constraint dishes_course_check check (char_length(course) between 1 and 12);

-- ==========================================================================
-- Seguridad (Row Level Security)
--   · Cualquiera puede LEER restaurantes y platos (es lo que ve el QR).
--   · Solo el dueño puede crear/cambiar/borrar su restaurante y sus platos.
--   · Cada cliente solo puede ver y cambiar SU perfil de alergias.
-- ==========================================================================
alter table public.restaurants enable row level security;
alter table public.dishes      enable row level security;
alter table public.profiles    enable row level security;

drop policy if exists "restaurantes: lectura pública" on public.restaurants;
drop policy if exists "restaurantes: el dueño crea"   on public.restaurants;
drop policy if exists "restaurantes: el dueño edita"  on public.restaurants;
drop policy if exists "restaurantes: el dueño borra"  on public.restaurants;
create policy "restaurantes: lectura pública" on public.restaurants for select using (true);
create policy "restaurantes: el dueño crea"   on public.restaurants for insert with check (owner = auth.uid());
create policy "restaurantes: el dueño edita"  on public.restaurants for update using (owner = auth.uid()) with check (owner = auth.uid());
create policy "restaurantes: el dueño borra"  on public.restaurants for delete using (owner = auth.uid());

drop policy if exists "platos: lectura pública" on public.dishes;
drop policy if exists "platos: el dueño gestiona" on public.dishes;
create policy "platos: lectura pública" on public.dishes for select using (true);
create policy "platos: el dueño gestiona" on public.dishes for all
  using (exists (select 1 from public.restaurants r where r.id = restaurant_id and r.owner = auth.uid()))
  with check (exists (select 1 from public.restaurants r where r.id = restaurant_id and r.owner = auth.uid()));

drop policy if exists "perfil: solo el propio" on public.profiles;
create policy "perfil: solo el propio" on public.profiles for all
  using (id = auth.uid()) with check (id = auth.uid());

-- Permisos de la API (por si el proyecto no los da automáticamente a tablas nuevas).
-- Las reglas RLS de arriba siguen decidiendo qué filas ve y cambia cada uno.
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on public.restaurants, public.dishes, public.profiles to authenticated;
grant select on public.dishes to anon;

-- No exponer quién es el dueño de cada restaurante a los visitantes anónimos
revoke select on public.restaurants from anon;
grant select (id, name, price, kind, sections, menu_date, menu_updated_at, created_at) on public.restaurants to anon;

-- ==========================================================================
-- Tiempo real: el cliente ve los cambios del menú sin recargar
-- ==========================================================================
alter table public.dishes replica identity full;
do $$ begin
  alter publication supabase_realtime add table public.dishes;
exception when duplicate_object then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.restaurants;
exception when duplicate_object then null; end $$;

-- ==========================================================================
-- Borrar la cuenta desde la app (correo incluido; por cascada, también
-- restaurante, platos y perfil). Solo puede borrar la suya propia.
-- ==========================================================================
create or replace function public.delete_my_account() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'No has iniciado sesión'; end if;
  delete from auth.users where id = auth.uid();
end $$;
revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;

-- ==========================================================================
-- Valoraciones de los restaurantes (versión 5), nota sobre 10
--
--   · Cada cliente con cuenta (correo confirmado) puede poner UNA nota del 1 al 10
--     a cada restaurante, y cambiarla o borrarla cuando quiera.
--   · El dueño no puede valorar su propio restaurante con esa misma cuenta.
--   · Nadie puede ver quién ha puesto cada nota: solo se publican los totales,
--     y la media aparece desde la primera valoración.
-- ==========================================================================
create table if not exists public.ratings (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  user_id       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  score         smallint not null check (score between 1 and 10),
  tags          text[] not null default '{}'
                check (cardinality(tags) <= 6 and tags <@ array['comida','trato','alergenos','rapido','precio','sitio']),
  created_at    timestamptz not null default now(),
  primary key (restaurant_id, user_id)
);
create index if not exists ratings_user_idx on public.ratings(user_id);

alter table public.ratings enable row level security;
revoke all on public.ratings from anon, authenticated;
grant select, insert, update, delete on public.ratings to authenticated;

drop policy if exists "valoraciones: ver la propia"    on public.ratings;
drop policy if exists "valoraciones: crear la propia"  on public.ratings;
drop policy if exists "valoraciones: cambiar la propia" on public.ratings;
drop policy if exists "valoraciones: borrar la propia" on public.ratings;
create policy "valoraciones: ver la propia" on public.ratings for select using (user_id = auth.uid());
create policy "valoraciones: borrar la propia" on public.ratings for delete using (user_id = auth.uid());
create policy "valoraciones: crear la propia" on public.ratings for insert with check (
  user_id = auth.uid()
  and not coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false)
  and not exists (select 1 from public.restaurants r where r.id = restaurant_id and r.owner = auth.uid()));
create policy "valoraciones: cambiar la propia" on public.ratings for update using (user_id = auth.uid()) with check (
  user_id = auth.uid()
  and not coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false)
  and not exists (select 1 from public.restaurants r where r.id = restaurant_id and r.owner = auth.uid()));

-- Resumen público. dist = cuántas notas hay de 9-10, 7-8, 5-6, 3-4 y 1-2.
create or replace function public.ratings_summary(rids uuid[])
returns table (restaurant_id uuid, dishes int, n int, avg numeric, dist int[], tags jsonb)
language sql stable security definer set search_path = '' as $$
  select r.id,
    (select count(*)::int from public.dishes d where d.restaurant_id = r.id and btrim(d.name) <> ''),
    s.n,
    case when s.n >= 1 then s.media end,
    case when s.n >= 1 then s.dist end,
    case when s.n >= 1 then (
      select coalesce(jsonb_agg(jsonb_build_object('k', t.k, 'n', t.c) order by t.c desc, t.k), '[]'::jsonb)
      from (select u.k, count(distinct v.user_id)::int as c
            from public.ratings v cross join lateral unnest(v.tags) as u(k)
            where v.restaurant_id = r.id group by u.k) t) end
  from public.restaurants r
  cross join lateral (
    select count(*)::int as n, round(pg_catalog.avg(v.score), 1) as media,
      array[count(*) filter (where v.score >= 9),
            count(*) filter (where v.score in (7,8)),
            count(*) filter (where v.score in (5,6)),
            count(*) filter (where v.score in (3,4)),
            count(*) filter (where v.score <= 2)]::int[] as dist
    from public.ratings v where v.restaurant_id = r.id) s
  where r.id = any (rids[1:30]);
$$;
revoke all on function public.ratings_summary(uuid[]) from public;
grant execute on function public.ratings_summary(uuid[]) to anon, authenticated;

-- ==========================================================================
-- Historial de cambios de los platos (versión 7)
-- ==========================================================================
-- Cada fila es un cambio de un plato: qué había antes (old_…), qué quedó y qué cuenta lo hizo.
-- Lo escribe la propia base de datos (trigger), no la app: el restaurante puede leer
-- el historial, pero no cambiarlo ni borrarlo. Solo se va al borrar la cuenta entera.
create table if not exists public.dish_log (
  id            bigint generated always as identity primary key,
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  dish_id       uuid not null,                       -- sin "references": sigue aquí aunque se borre el plato
  at            timestamptz not null default now(),
  user_id       uuid,                                -- cuenta que hizo el cambio (vacío = desde Supabase, no desde la app)
  email         text,                                -- su correo en ese momento (vacío = prueba sin cuenta)
  action        text not null check (action in ('inicio','alta','cambio','baja')),
  name          text not null,
  contains      text[] not null,
  traces        text[] not null,
  reviewed      boolean not null,
  on_today      boolean not null,
  old_name      text,
  old_contains  text[],
  old_traces    text[],
  old_reviewed  boolean,
  old_on_today  boolean
);
create index if not exists dish_log_restaurant_idx on public.dish_log(restaurant_id, id desc);

create or replace function public.log_dish_change() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  d public.dishes := case when tg_op = 'DELETE' then old else new end;
  o public.dishes := case when tg_op = 'UPDATE' then old end;
begin
  -- Mover un plato de sitio o de sección no cambia lo que ve el alérgico: no se apunta
  if tg_op = 'UPDATE' and (new.name, new.contains, new.traces, new.reviewed, new.on_today)
     is not distinct from (old.name, old.contains, old.traces, old.reviewed, old.on_today) then
    return null;
  end if;
  -- Al borrar la cuenta se borra el restaurante entero: no queda dónde apuntarlo
  if not exists (select 1 from public.restaurants r where r.id = d.restaurant_id) then return null; end if;
  insert into public.dish_log (restaurant_id, dish_id, user_id, email, action,
      name, contains, traces, reviewed, on_today,
      old_name, old_contains, old_traces, old_reviewed, old_on_today)
  values (d.restaurant_id, d.id, auth.uid(), nullif(auth.jwt() ->> 'email', ''),
      case tg_op when 'INSERT' then 'alta' when 'UPDATE' then 'cambio' else 'baja' end,
      d.name, d.contains, d.traces, d.reviewed, d.on_today,
      o.name, o.contains, o.traces, o.reviewed, o.on_today);
  return null;
end $$;
revoke all on function public.log_dish_change() from public, anon, authenticated;

drop trigger if exists dishes_log on public.dishes;
create trigger dishes_log after insert or update or delete on public.dishes
  for each row execute function public.log_dish_change();

alter table public.dish_log enable row level security;
revoke all on public.dish_log from anon, authenticated;
grant select on public.dish_log to authenticated;
drop policy if exists "historial: solo lo lee el dueño" on public.dish_log;
create policy "historial: solo lo lee el dueño" on public.dish_log for select
  using (exists (select 1 from public.restaurants r where r.id = restaurant_id and r.owner = auth.uid()));

-- Punto de partida: cómo está cada plato que ya existía al activar el historial
insert into public.dish_log (restaurant_id, dish_id, action, name, contains, traces, reviewed, on_today)
select d.restaurant_id, d.id, 'inicio', d.name, d.contains, d.traces, d.reviewed, d.on_today
from public.dishes d
where not exists (select 1 from public.dish_log l where l.dish_id = d.id);

-- ==========================================================================
-- Mesas y avisos de alergia a cocina (versiones 8 y 9)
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

-- dishes: lo que dice haber pedido, tal como estaba marcado al enviarlo:
-- [{"n":"Merluza","c":[suyos que contiene],"t":[suyos en trazas],"rev":revisado}]
alter table public.kitchen_notices add column if not exists dishes jsonb not null default '[]';
drop function if exists public.send_notice(uuid,int,text[],boolean);   -- la de antes, sin platos
drop function if exists public.notice_status(uuid);

-- 'ojo' = un plato que ha pedido lleva algo de lo que ha marcado (el texto lo compone la app)
alter table public.kitchen_notices drop constraint if exists kitchen_notices_reply_check;
alter table public.kitchen_notices add constraint kitchen_notices_reply_check check (reply in ('pulgar','ok','recibido','ojo'));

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
revoke all on function public.send_notice(uuid,int,text[],boolean,uuid[]), public.notice_status(uuid), public.withdraw_notice(uuid),
  public.my_notices(), public.notices_seen(uuid[]), public.reply_notice(uuid,text) from public, anon, authenticated;
grant execute on function public.send_notice(uuid,int,text[],boolean,uuid[]), public.notice_status(uuid), public.withdraw_notice(uuid) to anon, authenticated;
grant execute on function public.my_notices(), public.notices_seen(uuid[]), public.reply_notice(uuid,text) to authenticated;

-- Tiempo real: a cocina le llegan al momento
do $$ begin
  alter publication supabase_realtime add table public.kitchen_notices;
exception when duplicate_object then null; end $$;

-- ==========================================================================
-- Mapa de restaurantes (versión 11)
-- ==========================================================================
alter table public.restaurants add column if not exists lat     double precision;
alter table public.restaurants add column if not exists lng     double precision;
alter table public.restaurants add column if not exists address text;
alter table public.restaurants add column if not exists phone   text;
alter table public.restaurants add column if not exists hours   text;

alter table public.restaurants drop constraint if exists restaurants_place_ok;
alter table public.restaurants add constraint restaurants_place_ok check (
  (lat is null) = (lng is null)
  and (lat is null or (lat between -90 and 90 and lng between -180 and 180))
  and (address is null or char_length(address) <= 160)
  and (phone   is null or char_length(phone)   <= 20)
  and (hours   is null or char_length(hours)   <= 120));
create index if not exists restaurants_map_idx on public.restaurants(id) where lat is not null;

grant select (lat, lng, address, phone, hours) on public.restaurants to anon;

-- Las pruebas sin cuenta no pueden salir en el mapa: hace falta un correo confirmado
drop policy if exists "restaurantes: el dueño crea"  on public.restaurants;
drop policy if exists "restaurantes: el dueño edita" on public.restaurants;
create policy "restaurantes: el dueño crea" on public.restaurants for insert with check (
  owner = auth.uid() and (lat is null or not coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false)));
create policy "restaurantes: el dueño edita" on public.restaurants for update using (owner = auth.uid()) with check (
  owner = auth.uid() and (lat is null or not coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false)));
