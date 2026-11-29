// Generates stylized landscape "photos" as HTML for Chrome to screenshot.
import fs from 'fs';
const scenes = {
  sunset: {sky:['#2b1055','#7c2a6b','#e4572e','#ffb347','#ffe29a'], sun:'#fff3c4', sunY:0.55, hills:['#5b2a5e','#3d1f4a','#26163a','#160d26'], water:true},
  noon:   {sky:['#0f4c81','#3a86c8','#8ec5ff','#d9f0ff','#fff6e0'], sun:'#fffbe8', sunY:0.22, hills:['#5f9ea0','#3f7f86','#2c5f66','#1b3f46'], water:true},
  morning:{sky:['#1d2b64','#5a4e9c','#f78ca0','#f9c58d','#fff1cf'], sun:'#fff6dd', sunY:0.6, hills:['#7a5c9e','#5b4482','#3b2d60','#221a3d'], water:false},
};
function rnd(seed){let s=seed;return()=> (s=(s*16807)%2147483647)/2147483647;}
for (const [name,c] of Object.entries(scenes)) {
  const W=2400,H=1600,r=rnd(name.length*999+7);
  let hills='';
  c.hills.forEach((col,i)=>{
    const base=H*(0.55+i*0.08); let d=`M0 ${H} L0 ${base}`;
    for(let x=0;x<=W;x+=W/12){d+=` Q ${x+W/24} ${base-(r()*160+40)*(1-i*0.15)} ${x+W/12} ${base-(r()*60)}`;}
    d+=` L${W} ${H} Z`; hills+=`<path d="${d}" fill="${col}"/>`;
  });
  const stops=c.sky.map((s,i)=>`<stop offset="${i/(c.sky.length-1)}" stop-color="${s}"/>`).join('');
  const water=c.water?`<rect y="${H*0.82}" width="${W}" height="${H*0.18}" fill="url(#w)"/>`+Array.from({length:40},()=>`<rect x="${r()*W}" y="${H*0.83+r()*H*0.16}" width="${60+r()*220}" height="3" rx="1.5" fill="${c.sun}" opacity="${0.15+r()*0.35}"/>`).join(''):'';
  const html=`<html><body style="margin:0"><svg width="${W}" height="${H}" xmlns="http://www.w3.org/2000/svg">
  <defs><linearGradient id="g" x1="0" y1="0" x2="0" y2="1">${stops}</linearGradient>
  <linearGradient id="w" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${c.sky[3]}"/><stop offset="1" stop-color="${c.hills[3]}"/></linearGradient>
  <radialGradient id="glow"><stop offset="0" stop-color="${c.sun}" stop-opacity="0.9"/><stop offset="1" stop-color="${c.sun}" stop-opacity="0"/></radialGradient>
  <filter id="grain"><feTurbulence baseFrequency="0.9" numOctaves="2" seed="4"/><feColorMatrix values="0 0 0 0 0.5  0 0 0 0 0.5  0 0 0 0 0.5  0 0 0 0.06 0"/></filter></defs>
  <rect width="${W}" height="${H}" fill="url(#g)"/>
  <circle cx="${W*0.62}" cy="${H*c.sunY}" r="520" fill="url(#glow)"/>
  <circle cx="${W*0.62}" cy="${H*c.sunY}" r="130" fill="${c.sun}"/>
  ${hills}${water}
  <rect width="${W}" height="${H}" filter="url(#grain)"/></svg></body></html>`;
  fs.writeFileSync(`${name}.html`,html);
}
