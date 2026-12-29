-- ==========================================================================
-- ZeroAlergias · actualización 7 (historial de cambios de los platos)
-- Supabase → SQL Editor → New query → pega esto → Run. Se puede ejecutar más de una vez.
-- No cambia restaurantes, platos, cuentas ni notas: solo añade el historial.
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
