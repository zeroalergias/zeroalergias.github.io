/* ==========================================================================
   ZeroAlergias · mapa: lo que comparten la app del cliente y la del restaurante
   El mapa (Leaflet) y sus imágenes (OpenStreetMap) solo se piden al abrirlo.
   ========================================================================== */
const LEAFLET='https://cdn.jsdelivr.net/npm/leaflet@1.9.4/dist/';
let leafletP=null;
function loadLeaflet(){
  const add=(tag,o)=>new Promise((ok,no)=>{ const e=Object.assign(document.createElement(tag),{crossOrigin:'anonymous',...o}); e.onload=ok; e.onerror=()=>{ e.remove(); no(new Error('No se ha podido cargar el mapa. Comprueba tu internet.')) }; document.head.appendChild(e) });
  return leafletP ??= Promise.all([
    add('link',{rel:'stylesheet', href:LEAFLET+'leaflet.css', integrity:'sha384-sHL9NAb7lN7rfvG5lfHpm643Xkcjzp4jFvuavGOndn6pjVqS6ny56CAt3nsEVT4H'}),
    add('script',{src:LEAFLET+'leaflet.js', integrity:'sha384-cxOPjt7s7Iz04uaHJceBmS+qpjv2JkIHNVcuOrM+YHwZOmJGBXI00mdUXEq65HTH'}),
  ]).catch(e=>{ leafletP=null; throw e });
}
const SPAIN=[[36,-9.4],[43.8,3.4]];
function newMap(el){
  const anim=!reduceMotion(), m=L_().map(el,{zoomAnimation:anim, fadeAnimation:anim, markerZoomAnimation:anim});
  m.attributionControl.setPrefix(false);
  L_().tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png',{maxZoom:19, attribution:'© <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">OpenStreetMap</a>'}).addTo(m);
  return m;
}
const L_ = () => window.L;   // la app del cliente ya usa «L» para sus datos guardados

/* Dónde está este aparato. Solo se pregunta cuando la persona pulsa el botón. */
const whereAmI = () => new Promise((ok,no)=>{
  if(!navigator.geolocation) return no(new Error('Este navegador no puede decir dónde estás.'));
  navigator.geolocation.getCurrentPosition(p=>ok({lat:p.coords.latitude, lng:p.coords.longitude, acc:p.coords.accuracy}),
    e=>no(new Error(e.code===1?'No has dado permiso para ver tu ubicación. Puedes darlo en los ajustes del navegador.':'No se ha podido saber dónde estás. Prueba otra vez.')),
    {enableHighAccuracy:true, timeout:12000, maximumAge:60000});
});

/* Buscador de direcciones de OpenStreetMap (Nominatim). Solo al pulsar un botón: no admite uso intensivo. */
const NOMINATIM='https://nominatim.openstreetmap.org/';
async function askNominatim(path, q){
  const r=await fetch(NOMINATIM+path+'?'+new URLSearchParams({format:'jsonv2','accept-language':'es',...q})).catch(()=>null);
  if(!r || !r.ok) throw new Error('El buscador de direcciones no responde. Puedes colocar la chincheta a mano.');
  return r.json();
}
/* Todas las coincidencias (hay calles con el mismo nombre en varios pueblos): [{lat, lng, n}] */
async function findAddress(q){
  const seen=new Set();
  return (await askNominatim('search',{q, limit:6, countrycodes:'es', addressdetails:1})).map(r=>{
    const a=r.address||{}, city=a.city||a.town||a.village||a.municipality;
    return {lat:+r.lat, lng:+r.lon, n:[...new Set([[a.road||a.pedestrian||a.square||r.name, a.house_number].filter(Boolean).join(' '), a.postcode, city, a.province||a.state])].filter(Boolean).join(', ')};
  }).filter(r=>!seen.has(r.n) && seen.add(r.n));
}
async function addressAt({lat,lng}){
  const a=(await askNominatim('reverse',{lat, lon:lng, zoom:18})).address||{};
  return [[a.road||a.pedestrian||a.square, a.house_number].filter(Boolean).join(' '), a.city||a.town||a.village||a.municipality].filter(Boolean).join(', ');
}
const directionsUrl = p => `https://www.google.com/maps/dir/?api=1&destination=${p.lat},${p.lng}`;
const fmtDist = m => m<950 ? `a ${Math.max(10,Math.round(m/10)*10)} m` : `a ${(m/1000).toLocaleString('es-ES',{maximumFractionDigits:m<10000?1:0})} km`;
