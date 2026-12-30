/* ==========================================================================
   ZeroAlergias · capa de datos
   --------------------------------------------------------------------------
   Las dos apps hablan solo con este archivo. Hay dos "motores":
     · Supabase (base de datos y cuentas reales), si config.js tiene datos.
     · Demo local (localStorage), si no. Misma interfaz, para poder probar.
   Uso:  const DB = createDB('rest')  ó  createDB('alergia')
   Cada app guarda su sesión por separado, así un restaurante y un cliente
   pueden estar conectados a la vez en el mismo navegador.
   ========================================================================== */

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/* ---------- entrar con Google ----------
   Al volver de Google (o del enlace del correo de confirmación) la dirección trae la sesión o un error.
   Se mira aquí, antes de crear el cliente de Supabase, porque él la borra al leerla. */
const AUTH_RETURN = (()=>{
  const q=new URLSearchParams(location.hash.slice(1)), s=new URLSearchParams(location.search);
  const error=q.get('error')||s.get('error'); return q.has('access_token')||error ? {error} : null;
})();
const BACK='ms-vuelta';   // dónde estaba la persona antes de irse a Google
const saveBack = o => sessionStorage.setItem(BACK, JSON.stringify(o));
function takeBack(){ try{ const o=JSON.parse(sessionStorage.getItem(BACK)); sessionStorage.removeItem(BACK); return o }catch{ return null } }
const authErrorText = back => back ? 'No se ha entrado con Google. Prueba otra vez o usa tu correo.' : 'Ese enlace ya no vale. Entra con tu correo o crea la cuenta otra vez.';
const GOOGLE_ICO='<svg width="20" height="20" viewBox="0 0 48 48" aria-hidden="true"><path fill="#EA4335" d="M24 9.5c3.54 0 6.71 1.22 9.21 3.6l6.85-6.85C35.9 2.38 30.47 0 24 0 14.62 0 6.51 5.38 2.56 13.22l7.98 6.19C12.43 13.72 17.74 9.5 24 9.5z"/><path fill="#4285F4" d="M46.98 24.55c0-1.57-.15-3.09-.38-4.55H24v9.02h12.94c-.58 2.96-2.26 5.48-4.78 7.18l7.73 6c4.51-4.18 7.09-10.36 7.09-17.65z"/><path fill="#FBBC05" d="M10.53 28.59a14.5 14.5 0 0 1 0-9.18l-7.98-6.19a24 24 0 0 0 0 21.56l7.98-6.19z"/><path fill="#34A853" d="M24 48c6.48 0 11.93-2.13 15.89-5.81l-7.73-6c-2.15 1.45-4.92 2.3-8.16 2.3-6.26 0-11.57-4.22-13.47-9.91l-7.98 6.19C6.51 42.62 14.62 48 24 48z"/></svg>';
/* El botón nace escondido y solo aparece si Google está activado en Supabase */
const googleHtml = (after='') => `<div class="gwrap" hidden><button type="button" class="btn block gbtn">${GOOGLE_ICO}Continuar con Google</button>${after}</div>`;
async function bindGoogle(DB, {before, back, fail}){
  const w=document.querySelector('.gwrap'); if(!w || !await DB.hasGoogle()) return;
  w.hidden=false; const b=w.querySelector('.gbtn');
  b.onclick=async()=>{ if(before && !before()) return; b.disabled=true; saveBack(back?back():{}); try{ await DB.signInGoogle() }catch(e){ takeBack(); b.disabled=false; fail(e.message) } };
}

function niceError(e){
  const m = (e && (e.message || e.error_description || String(e))) || 'Error desconocido';
  if(/invalid login credentials/i.test(m)) return new Error('Correo o contraseña incorrectos.');
  if(/anonymous sign-ins are disabled/i.test(m)) return new Error('Probar sin cuenta no está activado en Supabase (Authentication → Allow anonymous sign-ins).');
  if(/already registered|already exists/i.test(m)) return new Error('Ya hay una cuenta con ese correo. Prueba a iniciar sesión.');
  if(/password should be at least|at least 6/i.test(m)) return new Error('La contraseña debe tener al menos 6 caracteres.');
  if(/email not confirmed/i.test(m)) return new Error('Tienes que confirmar tu correo: revisa tu bandeja de entrada.');
  if(/unable to validate email|invalid email|email address .* is invalid/i.test(m)) return new Error('Ese correo no parece válido.');
  if(/failed to fetch|network/i.test(m)) return new Error('Sin conexión. Comprueba tu internet e inténtalo de nuevo.');
  if(/rate limit/i.test(m)) return new Error('Demasiados intentos seguidos. Espera un minuto.');
  if(/column .*(kind|sections)|(kind|sections).* column|'(kind|sections)'/i.test(m)) return new Error('Falta actualizar la base de datos: ejecuta supabase/actualizacion-4.sql en Supabase.');
  if(/aviso_apagado/.test(m)) return new Error('Este restaurante no recibe avisos por la app. Díselo al personal.');
  if(/aviso_mesa/.test(m)) return new Error('Ese número de mesa no existe en este restaurante. Míralo debajo del QR.');
  if(/aviso_limite/.test(m)) return new Error('Hay demasiados avisos seguidos. Díselo directamente al personal.');
  if(/kitchen_notices_reply_check/.test(m)) return new Error('esta respuesta aún no está activada. Avisa al cliente en su mesa.');   // falta actualizacion-10.sql
  if(/aviso_plato/.test(m)) return new Error('El restaurante ha cambiado el menú. Cierra esto y vuelve a marcar tus platos.');
  if(/aviso_alergenos/.test(m)) return new Error('Marca al menos un alérgeno.');
  return new Error(m);
}

/* Conversión entre filas de la base de datos y objetos de la app */
const rowToDish = r => ({id:r.id, name:r.name, course:r.course, c:r.contains||[], t:r.traces||[], on:!!r.on_today, rev:!!r.reviewed, position:r.position||0});
const dishToRow = d => {
  const o={};
  if('name' in d) o.name=d.name; if('course' in d) o.course=d.course;
  if('c' in d) o.contains=d.c; if('t' in d) o.traces=d.t; if('on' in d) o.on_today=d.on; if('rev' in d) o.reviewed=d.rev;
  if('position' in d) o.position=d.position;
  return o;
};

/* Historial: una fila por cambio. old = cómo estaba antes (solo en los cambios) */
const rowToLog = r => ({id:r.id, dish:r.dish_id, at:r.at, by:r.email||null, user:r.user_id||null, action:r.action,
  name:r.name, c:r.contains||[], t:r.traces||[], rev:!!r.reviewed, on:!!r.on_today,
  old: r.action==='cambio' ? {name:r.old_name, c:r.old_contains||[], t:r.old_traces||[], rev:!!r.old_reviewed, on:!!r.old_on_today} : null});
const LOG_PAGE=100;
/* Principio y fin de un día (YYYY-MM-DD) en la hora de este móvil */
const dayRange = day => { const a=new Date(day+'T00:00'), b=new Date(a); b.setDate(b.getDate()+1); return [a.toISOString(), b.toISOString()] };

/* Aviso de alergia de una mesa a cocina */
const rowToNotice = r => ({id:r.id, mesa:r.table_no, allergens:r.allergens||[], traces:!!r.traces, at:r.created_at, seen:r.seen_at||null, reply:r.reply||null, dishes:r.dishes||[]});   // dishes: [{n, c, t, rev}], c y t solo con los alérgenos de quien avisa

function createDB(app){
  const hasCfg = typeof MS_CONFIG!=='undefined' && MS_CONFIG.SUPABASE_URL && MS_CONFIG.SUPABASE_ANON_KEY;
  if(hasCfg && window.supabase) return supabaseDB(app);
  return demoDB(app);
}

/* ------------------------------------------------------------------ */
function supabaseDB(app){
  const sb = window.supabase.createClient(MS_CONFIG.SUPABASE_URL, MS_CONFIG.SUPABASE_ANON_KEY,
    {auth:{storageKey:'ms-'+app+'-auth', persistSession:true, autoRefreshToken:true}});
  let uid=null, google=null;
  const ok = ({data,error}) => { if(error) throw niceError(error); return data };
  return {
    mode:'supabase',
    /* Sin conexión no se sabe si la sesión vale, pero sigue guardada: se avisa en vez de pedir que entre otra vez */
    async session(){ const {data,error}=await sb.auth.getSession(); if(error && error.name==='AuthRetryableFetchError') throw niceError({message:'Failed to fetch'});
      const s=data.session; if(s) try{ navigator.storage?.persist?.().catch(()=>{}) }catch{}   // que el navegador no la borre para hacer sitio
      uid=s?s.user.id:null; return s?{user:{id:s.user.id,email:s.user.email||null,anon:!!s.user.is_anonymous}}:null },
    /* Probar sin cuenta: usuario anónimo (en Supabase: Authentication → Sign In / Providers → "Allow anonymous sign-ins") */
    async signInAnon(){ const d=ok(await sb.auth.signInAnonymously()); uid=d.user.id; return {id:d.user.id,email:null,anon:true} },
    /* Convertir la cuenta de prueba en una cuenta con correo, sin perder nada */
    async upgrade(email,password){ ok(await sb.auth.updateUser({email,password})); return {needsConfirm:true} },
    async signUp(email,password){
      const {data,error}=await sb.auth.signUp({email,password, options:{emailRedirectTo: location.href.split('#')[0]}});
      if(error) throw niceError(error);
      if(data.user && Array.isArray(data.user.identities) && !data.user.identities.length) throw niceError({message:'already registered'});
      uid = data.session ? data.user.id : null;
      return {needsConfirm: !data.session};
    },
    async signIn(email,password){ const d=ok(await sb.auth.signInWithPassword({email,password})); uid=d.user.id; return {id:d.user.id,email:d.user.email} },
    hasGoogle(){ return google ??= fetch(MS_CONFIG.SUPABASE_URL+'/auth/v1/settings',{headers:{apikey:MS_CONFIG.SUPABASE_ANON_KEY}}).then(r=>r.json()).then(s=>!!s.external.google).catch(()=>{ google=null; return false }) },
    async signInGoogle(){ ok(await sb.auth.signInWithOAuth({provider:'google', options:{redirectTo: location.origin+location.pathname, queryParams:{prompt:'select_account'}}})) },
    async signOut(){ await sb.auth.signOut({scope:'local'}); uid=null },   // solo en este aparato: los demás siguen dentro

    async myRestaurant(){ return ok(await sb.from('restaurants').select('*').eq('owner',uid).maybeSingle()) },
    async createRestaurant({name,price,kind='dia',sections=null,terms_accepted_at=null}){ return ok(await sb.from('restaurants').insert({owner:uid,name,price,kind,...(sections?{sections}:{}),terms_accepted_at,menu_date:todayISO(),menu_updated_at:new Date().toISOString()}).select().single()) },
    async updateRestaurant(id,patch){ ok(await sb.from('restaurants').update(patch).eq('id',id)) },
    /* ---- mapa (supabase/actualizacion-11.sql) ----
       Poner, cambiar o quitar (lat y lng vacíos) el sitio del restaurante. Hace falta un correo confirmado. */
    async savePlace(id,p){
      const send=()=>sb.from('restaurants').update(p).eq('id',id), denied=e=>e && /row-level security/i.test(e.message);
      let {error}=await send();
      if(denied(error)){ await sb.auth.refreshSession(); ({error}=await send()) }   // por si acaba de confirmar el correo
      if(denied(error)) throw new Error('Para salir en el mapa, confirma antes tu correo con el enlace que te enviamos.');
      if(error) throw niceError(error);
    },
    /* Restaurantes que han puesto su ubicación, o null si la base de datos aún no tiene la actualización */
    async places(){
      const {data,error}=await sb.from('restaurants').select('id,name,kind,tables,lat,lng,address,phone,hours').not('lat','is',null).order('id').limit(1000);
      if(error){ if(['42703','42501','PGRST204'].includes(error.code)) return null; throw niceError(error) }
      return data;
    },
    async dishes(rid){ return ok(await sb.from('dishes').select('*').eq('restaurant_id',rid).order('position').order('created_at')).map(rowToDish) },
    async addDish(rid,d){ return rowToDish(ok(await sb.from('dishes').insert({...dishToRow(d),restaurant_id:rid}).select().single())) },
    async addDishes(rid,list){ if(!list.length) return []; return ok(await sb.from('dishes').insert(list.map(d=>({...dishToRow(d),restaurant_id:rid}))).select()).map(rowToDish) },
    async updateDish(id,patch){ ok(await sb.from('dishes').update(dishToRow(patch)).eq('id',id)) },
    async deleteDish(id){ ok(await sb.from('dishes').delete().eq('id',id)) },
    /* ---- historial de cambios (supabase/actualizacion-7.sql) ----
       Lo escribe la base de datos sola; aquí solo se lee, de más nuevo a más viejo.
       Devuelve {list, more}, o null si la base de datos todavía no tiene la actualización. */
    async history(rid,{day=null, before=null, limit=LOG_PAGE}={}){
      let q=sb.from('dish_log').select('*').eq('restaurant_id',rid);
      if(day){ const [a,b]=dayRange(day); q=q.gte('at',a).lt('at',b) }
      if(before) q=q.lt('id',before);
      const {data,error}=await q.order('id',{ascending:false}).limit(limit+1);
      if(error){ if(error.code==='42P01' || error.code==='PGRST205') return null; throw niceError(error) }
      return {list:data.slice(0,limit).map(rowToLog), more:data.length>limit};
    },
    /* Día nuevo: ningún plato está en el menú hasta que el restaurante lo añada */
    async startDay(rid){
      ok(await sb.from('dishes').update({on_today:false}).eq('restaurant_id',rid));
      ok(await sb.from('restaurants').update({menu_date:todayISO(), menu_updated_at:new Date().toISOString()}).eq('id',rid));
    },

    async publicMenu(rid){
      if(!UUID_RE.test(rid)) return null;
      // kind = 'dia' (menú del día) o 'carta' (carta fija); sections = secciones de la carta.
      // Si la base de datos aún no tiene esas columnas, se piden sin ellas.
      let q;
      for(const extra of [',kind,sections,tables', ',kind,sections', ',kind', '']){
        q = await sb.from('restaurants').select('id,name,price,menu_date,menu_updated_at'+extra).eq('id',rid).maybeSingle();
        if(!(q.error && /kind|sections|tables/i.test(q.error.message||''))) break;
      }
      const r = ok(q);
      if(!r) return null;
      const ds = ok(await sb.from('dishes').select('*').eq('restaurant_id',rid).eq('on_today',true).order('position').order('created_at')).map(rowToDish);
      return {restaurant:r, dishes:ds};
    },
    watchMenu(rid, cb){
      if(!UUID_RE.test(rid)) return ()=>{};
      const ch = sb.channel('menu-'+rid)
        .on('postgres_changes',{event:'*',schema:'public',table:'dishes',filter:'restaurant_id=eq.'+rid}, ()=>cb())
        .on('postgres_changes',{event:'*',schema:'public',table:'restaurants',filter:'id=eq.'+rid}, ()=>cb())
        .subscribe();
      return ()=>sb.removeChannel(ch);
    },

    /* ---- avisos de alergia a cocina (supabase/actualizacion-8.sql) ----
       Cliente: enviar, mirar cómo va (null = ya no existe) y retirar. */
    async sendNotice(rid,{mesa,allergens,traces,platos}){
      const a={rid, mesa, alg:allergens, trazas:traces}, r=await sb.rpc('send_notice', platos.length?{...a,platos}:a);
      if(r.error && r.error.code==='PGRST202' && platos.length) return ok(await sb.rpc('send_notice',a));   // falta actualizacion-9.sql: que al menos llegue la alergia
      return ok(r);
    },
    async noticeStatus(id){ const r=ok(await sb.rpc('notice_status',{nid:id}))[0]; return r ? rowToNotice({...r,id}) : null },
    async withdrawNotice(id){ ok(await sb.rpc('withdraw_notice',{nid:id})) },
    /* Cocina */
    async notices(){ return ok(await sb.rpc('my_notices')).map(rowToNotice) },
    async noticesSeen(ids){ ok(await sb.rpc('notices_seen',{ids})) },
    async replyNotice(id,reply){ ok(await sb.rpc('reply_notice',{nid:id, r:reply})) },
    watchNotices(rid, cb){
      const ch=sb.channel('avisos-'+rid).on('postgres_changes',{event:'*',schema:'public',table:'kitchen_notices',filter:'restaurant_id=eq.'+rid}, ()=>cb()).subscribe();
      return ()=>sb.removeChannel(ch);
    },

    async profile(){ return ok(await sb.from('profiles').select('name,allergens,traces,consent_at').eq('id',uid).maybeSingle()) },
    async saveProfile(p){ ok(await sb.from('profiles').upsert({id:uid, name:p.name, allergens:p.allergens, traces:p.traces, consent_at:p.consent_at||null})) },
    async deleteProfile(){ ok(await sb.from('profiles').delete().eq('id',uid)) },
    /* ---- valoraciones (supabase/actualizacion-5.sql) ----
       ratings devuelve {idRestaurante:{dishes,n,avg,dist,tags}}, o null si la base de datos
       todavía no tiene la actualización: entonces las apps no enseñan nada de valoraciones. */
    async ratings(rids){
      const ids=rids.filter(x=>UUID_RE.test(x)); if(!ids.length) return {};
      const parts=[]; for(let i=0;i<ids.length;i+=30) parts.push(ids.slice(i,i+30));   // la función admite 30 por llamada
      const res=await Promise.all(parts.map(rids=>sb.rpc('ratings_summary',{rids}))); if(res.some(r=>r.error)) return null;
      return Object.fromEntries(res.flatMap(r=>r.data).map(r=>[r.restaurant_id,r]));
    },
    /* 'ok' = puede valorar · 'anon' = prueba sin correo · 'none' = sin sesión */
    async canRate(){
      let {data:{session:s}}=await sb.auth.getSession(); if(!s) return 'none';
      if(s.user.is_anonymous){ const r=await sb.auth.refreshSession(); s=r.data.session||s }   // por si acaba de confirmar el correo
      return s.user.is_anonymous ? 'anon' : 'ok';
    },
    /* ¿El restaurante es de esta misma cuenta? (el mismo correo sirve para las dos apps) */
    async isOwner(rid){ if(!uid) return false; const {data}=await sb.from('restaurants').select('id').eq('id',rid).eq('owner',uid).maybeSingle(); return !!data },
    async myRating(rid){ if(!uid) return null; return ok(await sb.from('ratings').select('score,tags').eq('restaurant_id',rid).eq('user_id',uid).maybeSingle()) },
    async rate(rid,{score,tags}){
      const send=()=>sb.from('ratings').upsert({restaurant_id:rid,user_id:uid,score,tags}), denied=e=>e && /row-level security/i.test(e.message);
      let {error}=await send();
      // el permiso guardado puede ser de antes de confirmar el correo: se renueva y se prueba otra vez
      if(denied(error)){ await sb.auth.refreshSession(); ({error}=await send()) }
      if(denied(error)) throw new Error(await this.isOwner(rid) ? 'Este restaurante es de tu cuenta: no puedes ponerle nota.' : 'No se ha podido publicar. Cierra sesión, vuelve a entrar con tu correo e inténtalo otra vez.');
      if(error) throw niceError(error);
    },
    async unrate(rid){ ok(await sb.from('ratings').delete().eq('restaurant_id',rid).eq('user_id',uid)) },
    /* Borrar la cuenta entera, correo incluido. Por cascada se van también el restaurante,
       sus platos y el perfil. Necesita la función delete_my_account (supabase/actualizacion-3.sql);
       si aún no está instalada, al menos se borran todos los datos y se avisa. */
    async deleteAccount(){
      const {error}=await sb.rpc('delete_my_account');
      let full=true;
      if(error){
        full=false;
        await sb.from('ratings').delete().eq('user_id',uid);   // si la tabla aún no existe, no pasa nada
        ok(await sb.from('profiles').delete().eq('id',uid));
        ok(await sb.from('restaurants').delete().eq('owner',uid));
      }
      await sb.auth.signOut({scope:'local'}); uid=null;
      return {full};
    },
  };
}

/* ------------------------------------------------------------------ */
/* Modo demo: una "base de datos" en localStorage compartida por las dos
   apps del mismo navegador. Las contraseñas se guardan con un hash simple
   solo para no dejarlas en claro: NO es seguridad real.               */
function demoDB(app){
  const KEY='msdb', SKEY='msdb.session.'+app;
  const load = () => { try{ return JSON.parse(localStorage.getItem(KEY)) || {} }catch{ return {} } };
  const db = () => { const d=load(); d.users??=[]; d.restaurants??=[]; d.dishes??=[]; d.profiles??=[]; d.ratings??=[]; d.log??=[]; d.notices=(d.notices||[]).filter(x=>Date.now()-new Date(x.created_at)<864e5); return d };
  const save = d => localStorage.setItem(KEY, JSON.stringify(d));
  const id = () => crypto.randomUUID ? crypto.randomUUID() : 'xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g,()=>(Math.random()*16|0).toString(16));
  const hash = s => { let h=5381; for(const ch of s) h=((h<<5)+h+ch.charCodeAt(0))|0; return 'h'+(h>>>0).toString(36) };
  const uid = () => localStorage.getItem(SKEY);
  const wait = (v) => new Promise(r=>setTimeout(()=>r(v), 120));   // simula la red
  /* Historial: lo mismo que hace el trigger de la base de datos real */
  const LOGGED=['name','contains','traces','reviewed','on_today'];
  const log = (d,action,row,old,at=new Date().toISOString()) => {
    if(old && LOGGED.every(k=>JSON.stringify(row[k])===JSON.stringify(old[k]))) return;
    const u=d.users.find(x=>x.id===uid()), e={id:(d.log.at(-1)?.id||0)+1, restaurant_id:row.restaurant_id, dish_id:row.id, at, user_id:uid(), email:u?.email||null, action};
    LOGGED.forEach(k=>{ e[k]=row[k]; if(old) e['old_'+k]=old[k] }); d.log.push(e);
  };
  const valid = (email,pw) => {
    if(!/^\S+@\S+\.\S+$/.test(email)) throw niceError({message:'invalid email'});
    if(!pw || pw.length<6) throw niceError({message:'at least 6'});
  };
  return {
    mode:'demo',
    async session(){ const u=db().users.find(x=>x.id===uid()); return wait(u?{user:{id:u.id,email:u.email||null,anon:!u.email}}:null) },
    async signInAnon(){ const d=db(); const u={id:id(), email:null, pw:null}; d.users.push(u); save(d); localStorage.setItem(SKEY,u.id); return wait({id:u.id,email:null,anon:true}) },
    async upgrade(email,password){
      email=email.trim().toLowerCase(); valid(email,password);
      const d=db(); if(d.users.some(u=>u.email===email)) throw niceError({message:'already registered'});
      Object.assign(d.users.find(u=>u.id===uid()), {email, pw:hash(password)}); save(d); return wait({needsConfirm:false});
    },
    async signUp(email,password){
      email=email.trim().toLowerCase(); valid(email,password);
      const d=db(); if(d.users.some(u=>u.email===email)) throw niceError({message:'already registered'});
      const u={id:id(), email, pw:hash(password)}; d.users.push(u); save(d); localStorage.setItem(SKEY,u.id);
      return wait({needsConfirm:false});
    },
    async signIn(email,password){
      email=email.trim().toLowerCase();
      const u=db().users.find(x=>x.email===email && x.pw===hash(password));
      if(!u) throw niceError({message:'invalid login credentials'});
      localStorage.setItem(SKEY,u.id); return wait({id:u.id,email:u.email});
    },
    async hasGoogle(){ return false },
    async signOut(){ localStorage.removeItem(SKEY) },

    async myRestaurant(){ return wait(db().restaurants.find(r=>r.owner===uid()) || null) },
    async createRestaurant({name,price,kind='dia',sections=null,terms_accepted_at=null}){ const d=db(); const r={id:id(),owner:uid(),name,price,kind,sections,tables:null,lat:null,lng:null,address:null,phone:null,hours:null,terms_accepted_at,menu_date:todayISO(),menu_updated_at:new Date().toISOString()}; d.restaurants.push(r); save(d); return wait(r) },
    async updateRestaurant(rid,patch){ const d=db(); Object.assign(d.restaurants.find(r=>r.id===rid && r.owner===uid()), patch); save(d) },
    async savePlace(rid,p){ return this.updateRestaurant(rid,p) },
    async places(){ return wait(db().restaurants.filter(r=>r.lat!=null).map(({owner,...r})=>r)) },
    async dishes(rid){ return wait(db().dishes.filter(x=>x.restaurant_id===rid).sort((a,b)=>a.position-b.position).map(rowToDish)) },
    async addDish(rid,dish){ const d=db(); const row={position:0,contains:[],traces:[],on_today:true,reviewed:false,...dishToRow(dish),id:id(),restaurant_id:rid,created_at:Date.now()}; d.dishes.push(row); log(d,'alta',row); save(d); return wait(rowToDish(row)) },
    async addDishes(rid,list){ const out=[]; for(const x of list) out.push(await this.addDish(rid,x)); return out },
    async updateDish(did,patch){ const d=db(), row=d.dishes.find(x=>x.id===did), old={...row}; Object.assign(row, dishToRow(patch)); log(d,'cambio',row,old); save(d) },
    async deleteDish(did){ const d=db(), row=d.dishes.find(x=>x.id===did); if(row) log(d,'baja',row); d.dishes=d.dishes.filter(x=>x.id!==did); save(d) },
    async startDay(rid){
      const d=db(), at=new Date().toISOString();
      d.dishes.forEach(x=>{ if(x.restaurant_id===rid){ const old={...x}; x.on_today=false; log(d,'cambio',x,old,at) } });
      Object.assign(d.restaurants.find(r=>r.id===rid && r.owner===uid()), {menu_date:todayISO(), menu_updated_at:new Date().toISOString()});
      save(d); return wait();
    },
    async history(rid,{day=null, before=null, limit=LOG_PAGE}={}){
      let l=db().log.filter(x=>x.restaurant_id===rid && (!before || x.id<before));
      if(day){ const [a,b]=dayRange(day); l=l.filter(x=>x.at>=a && x.at<b) }
      l.reverse(); return wait({list:l.slice(0,limit).map(rowToLog), more:l.length>limit});
    },

    async publicMenu(rid){
      const d=db(), r=d.restaurants.find(x=>x.id===rid); if(!r) return wait(null);
      const {owner, ...pub} = r;
      return wait({restaurant:pub, dishes:d.dishes.filter(x=>x.restaurant_id===rid && x.on_today).sort((a,b)=>a.position-b.position).map(rowToDish)});
    },
    watchMenu(rid, cb){ const h=e=>{ if(e.key===KEY) cb() }; addEventListener('storage',h); return ()=>removeEventListener('storage',h) },

    async sendNotice(rid,{mesa,allergens,traces,platos}){
      const d=db(), r=d.restaurants.find(x=>x.id===rid), bad=m=>{ throw niceError({message:m}) };
      if(!r?.tables) bad('aviso_apagado'); if(!(mesa>=1 && mesa<=r.tables)) bad('aviso_mesa'); if(!allergens.length) bad('aviso_alergenos');
      const ds=d.dishes.filter(x=>x.restaurant_id===rid && x.on_today && platos.includes(x.id)).sort((a,b)=>a.position-b.position); if(ds.length!==platos.length) bad('aviso_plato');
      const mio=l=>l.filter(k=>allergens.includes(k)), dishes=ds.map(x=>({n:x.name, c:mio(x.contains), t:mio(x.traces).filter(k=>!x.contains.includes(k)), rev:x.reviewed}));
      const n={id:id(), restaurant_id:rid, table_no:mesa, allergens, traces, dishes, created_at:new Date().toISOString(), seen_at:null, reply:null};
      d.notices.push(n); save(d); return wait(n.id);
    },
    async noticeStatus(nid){ const n=db().notices.find(x=>x.id===nid); return wait(n?rowToNotice(n):null) },
    async withdrawNotice(nid){ const d=db(); d.notices=d.notices.filter(x=>x.id!==nid); save(d); return wait() },
    async notices(){ const d=db(), r=d.restaurants.find(x=>x.owner===uid()); return wait(d.notices.filter(x=>x.restaurant_id===r?.id).reverse().map(rowToNotice)) },
    async noticesSeen(ids){ const d=db(); d.notices.forEach(x=>{ if(ids.includes(x.id)) x.seen_at??=new Date().toISOString() }); save(d) },
    async replyNotice(nid,reply){ const d=db(), n=d.notices.find(x=>x.id===nid); if(n && !n.reply){ n.reply=reply; n.seen_at??=new Date().toISOString() } save(d); return wait() },
    watchNotices(rid, cb){ return this.watchMenu(rid, cb) },

    async profile(){ const p=db().profiles.find(x=>x.id===uid()); return wait(p?{name:p.name,allergens:p.allergens,traces:p.traces,consent_at:p.consent_at||null}:null) },
    async saveProfile(p){ const d=db(); d.profiles=d.profiles.filter(x=>x.id!==uid()); d.profiles.push({id:uid(),name:p.name,allergens:p.allergens,traces:p.traces,consent_at:p.consent_at||null}); save(d) },
    async deleteProfile(){ const d=db(); d.profiles=d.profiles.filter(x=>x.id!==uid()); save(d) },
    async ratings(rids){
      const d=db(), out={};
      for(const rid of rids){
        if(!d.restaurants.some(r=>r.id===rid)) continue;
        const v=d.ratings.filter(x=>x.restaurant_id===rid), n=v.length, show=n>=RATE_MIN, c={};
        v.forEach(x=>x.tags.forEach(k=>c[k]=(c[k]||0)+1));
        out[rid]={dishes:d.dishes.filter(x=>x.restaurant_id===rid && x.name.trim()).length, n,
          avg: show ? Math.round(v.reduce((a,x)=>a+x.score,0)/n*10)/10 : null,
          dist: show ? [9,7,5,3,1].map(lo=>v.filter(x=>x.score===lo||x.score===lo+1).length) : null,
          tags: show ? Object.entries(c).map(([k,n])=>({k,n})).sort((a,b)=>b.n-a.n) : null};
      }
      return wait(out);
    },
    async canRate(){ const u=db().users.find(x=>x.id===uid()); return !u?'none':u.email?'ok':'anon' },
    async isOwner(rid){ return !!uid() && db().restaurants.some(r=>r.id===rid && r.owner===uid()) },
    async myRating(rid){ const r=db().ratings.find(x=>x.restaurant_id===rid && x.user_id===uid()); return wait(r?{score:r.score,tags:r.tags}:null) },
    async rate(rid,{score,tags}){
      const d=db(); if(d.restaurants.some(r=>r.id===rid && r.owner===uid())) throw new Error('Este restaurante es de tu cuenta: no puedes ponerle nota.');
      d.ratings=d.ratings.filter(x=>!(x.restaurant_id===rid && x.user_id===uid())); d.ratings.push({restaurant_id:rid,user_id:uid(),score,tags}); save(d); return wait();
    },
    async unrate(rid){ const d=db(); d.ratings=d.ratings.filter(x=>!(x.restaurant_id===rid && x.user_id===uid())); save(d); return wait() },
    async deleteAccount(){
      const d=db(), me=uid(), rids=d.restaurants.filter(r=>r.owner===me).map(r=>r.id);
      d.dishes=d.dishes.filter(x=>!rids.includes(x.restaurant_id));
      d.log=d.log.filter(x=>!rids.includes(x.restaurant_id)); d.notices=d.notices.filter(x=>!rids.includes(x.restaurant_id));
      d.restaurants=d.restaurants.filter(r=>r.owner!==me);
      d.profiles=d.profiles.filter(x=>x.id!==me);
      d.ratings=d.ratings.filter(x=>x.user_id!==me && !rids.includes(x.restaurant_id));
      d.users=d.users.filter(u=>u.id!==me);
      save(d); localStorage.removeItem(SKEY); return wait({full:true});
    },
  };
}
