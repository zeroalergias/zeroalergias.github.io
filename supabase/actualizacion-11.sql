-- ==========================================================================
-- ZeroAlergias · actualización 11 (mapa de restaurantes)
-- Supabase → SQL Editor → New query → pega esto → Run. Se puede ejecutar más de una vez.
-- No borra ni cambia nada de lo que ya hay: nadie sale en el mapa hasta que pone su ubicación.
-- ==========================================================================
-- lat y lng: dónde está el local (vacío = no sale en el mapa). Lo demás es opcional.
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
