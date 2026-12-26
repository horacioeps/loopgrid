/// La página que ve la tableta. JavaScript de 2012 (ES5, sin flexbox, sin transform sin prefijo): tiene que
/// ir en el Safari de iOS 6 del iPad 2. Todo se coloca con posiciones absolutas y porcentajes.
/// Los nombres de clips y pads se escriben siempre con textContent: nunca como HTML.
enum TabletPage {
    static let html = ##"""
<!DOCTYPE html>
<html lang="es"><head><meta charset="utf-8"><title>LoopGrid</title>
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<meta name="apple-mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-title" content="LoopGrid">
<meta name="apple-mobile-web-app-status-bar-style" content="black">
<style>
*{margin:0;padding:0;-webkit-box-sizing:border-box;box-sizing:border-box;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;-webkit-tap-highlight-color:rgba(0,0,0,0)}
html,body{width:100%;height:100%;overflow:hidden;background:#141416;color:#eee;font:13px/1.15 Helvetica,Arial,sans-serif}
div{position:absolute;overflow:hidden}
.b{background:#2c2c31;border-radius:6px;text-align:center;font-weight:bold;cursor:pointer}
.b.on{background:#e9e9ee;color:#111}.b.go{background:#2fbf62;color:#04130a}.b.off{opacity:.3}
.b.dn,.c.dn{background:#fff !important;color:#111 !important}
.mid{left:0;right:0;top:50%;margin-top:-8px;height:17px;padding:0 3px;white-space:nowrap;text-align:center}
.c{border-radius:5px;font-size:11px;font-weight:bold;cursor:pointer;border:2px solid transparent}
.c .n{left:5px;right:4px;top:4px;bottom:3px;word-wrap:break-word}
.c .v{right:0;top:0;padding:1px 4px;font-size:9px;background:#ccc;color:#111;border-radius:0 0 0 4px}
.c.play{border-color:#fff}.c.wait{border-color:#ffb020}
.w{background:#77777d;border-radius:0 0 6px 6px;border:1px solid #141416}.k{background:#232327;border-radius:0 0 5px 5px;border:1px solid #141416}
.w.in{background:#cdebd6}.k.in{background:#3d8f5c}.w.to{background:#37d070}.k.to{background:#22b558}
.w.dn,.k.dn{background:#ffd24a}
.kn{left:0;right:0;bottom:8px;height:16px;text-align:center;font-weight:bold;color:#111}.k .kn{color:#eee;font-size:11px}
#gate{left:0;top:0;right:0;bottom:0;background:#141416;z-index:9;text-align:center}
#gate p{margin:6% 0 2%;font-size:22px}#pin{position:static;height:46px;font-size:40px;letter-spacing:12px}#pad{position:relative;width:270px;height:330px;margin:12px auto}
#line{background:#3a3a40;border-radius:3px}.dot{border-radius:50%;background:#444;text-align:center;font-weight:bold}
#knob{border-radius:50%;background:#ffb020;border:3px solid #fff}
.lab{color:#9a9aa2;font-size:12px;white-space:nowrap}
</style></head><body>
<div id="top" style="left:0;top:0;right:0;height:44px"></div>
<div id="main" style="left:0;right:0;top:48px;bottom:84px"></div>
<div id="mix" style="left:0;right:0;bottom:0;height:80px"></div>
<div id="gate"><p id="msg">Conectando…</p><div id="pin"></div><div id="pad"></div></div>
<script>
(function(){
'use strict';
var HUES=[0,205,58,274,29,176,313,241],NOTES=['Do','Do#','Re','Mib','Mi','Fa','Fa#','Sol','Lab','La','Sib','Si'],BLACK=[1,3,6,8,10];
var ws=null,S=null,view='clips',beat=-1,pin='',tried='',hello=false,lastSeen=0;
var oct=load('oct',3),only=load('only',0),snd=load('snd',-1);
function load(k,d){try{var v=localStorage.getItem('lg-'+k);return v===null?d:JSON.parse(v);}catch(e){return d;}}
function save(k,v){try{localStorage.setItem('lg-'+k,JSON.stringify(v));}catch(e){}}
function $(i){return document.getElementById(i);}
function el(p,cls,x,y,w,h){var d=document.createElement('div');d.className=cls||'';if(x!==undefined){d.style.left=x+'%';d.style.top=y+'%';d.style.width=w+'%';d.style.height=h+'%';}p.appendChild(d);return d;}
function btn(p,text,x,y,w,h,f){var d=el(p,'b',x,y,w,h),t=el(d,'mid');t.textContent=text;d._t=t;d._dn=f;return d;}
function label(d,t){if(d._t.textContent!==t)d._t.textContent=t;}
function cls(d,c){if(d._c!==c){d._c=c;d.className=c+(d._held?' dn':'');}}
function clear(d){while(d.firstChild)d.removeChild(d.firstChild);}
function send(o){if(ws&&ws.readyState===1)ws.send(JSON.stringify(o));}

/* Dedos: cada uno guarda lo que pisa. En las teclas se puede arrastrar de una a otra. */
var held={};
function find(n){while(n&&n!==document){if(n._dn||n._drag)return n;n=n.parentNode;}return null;}
function press(id,n,x,y){if(!n)return;held[id]=n;n._held=1;if(n._dn){if(n.className.indexOf(' dn')<0)n.className+=' dn';n._dn();}else n._drag(x,y);}
function release(id){var n=held[id];delete held[id];if(!n)return;for(var k in held)if(held[k]===n)return;n._held=0;n.className=n.className.replace(' dn','');}
function slide(id,x,y){var n=held[id];if(!n)return;if(n._drag){n._drag(x,y);return;}if(!n._key)return;var m=find(document.elementFromPoint(x,y));if(m&&m._key&&m!==n){release(id);press(id,m,x,y);}}
var touch='ontouchstart' in window;
if(touch){
document.addEventListener('touchstart',function(e){e.preventDefault();for(var i=0;i<e.changedTouches.length;i++){var t=e.changedTouches[i];press(t.identifier,find(document.elementFromPoint(t.clientX,t.clientY)),t.clientX,t.clientY);}},{passive:false});
document.addEventListener('touchmove',function(e){e.preventDefault();for(var i=0;i<e.changedTouches.length;i++){var t=e.changedTouches[i];slide(t.identifier,t.clientX,t.clientY);}},{passive:false});
var up=function(e){for(var i=0;i<e.changedTouches.length;i++)release(e.changedTouches[i].identifier);};
document.addEventListener('touchend',up,false);document.addEventListener('touchcancel',up,false);
}
document.addEventListener('mousedown',function(e){press('m',find(e.target),e.clientX,e.clientY);},false);
document.addEventListener('mousemove',function(e){slide('m',e.clientX,e.clientY);},false);
document.addEventListener('mouseup',function(){release('m');},false);

/* Barra de arriba */
var T={};
function top_(){
var p=$('top');clear(p);
T.play=btn(p,'▶',.5,8,6,84,function(){send({c:'play'});});
T.stop=btn(p,'■',7,8,6,84,function(){send({c:'stopAll'});});
T.info=el(p,'lab',14,8,13,84);T.info.style.fontSize='13px';T.info.style.color='#eee';T.info.style.whiteSpace='normal';T.info.style.lineHeight='17px';
T.d=[];for(var i=0;i<4;i++)(function(i){T.d.push(btn(p,'ABCD'.charAt(i),28+i*10,8,9.4,84,function(){send({c:'deck',d:i});}));})(i);
T.v={};var vs=[['clips','CLIPS'],['keys','TECLAS'],['pads','PADS']];
for(i=0;i<3;i++)(function(v,i){T.v[v[0]]=btn(p,v[1],69+i*10.4,8,9.8,84,function(){view=v[0];build();});})(vs[i],i);
}
/* CLIPS */
var G=null;
function buildClips(){
var p=$('main'),w=92/8,h=88/8;G={h:[],c:[],s:[],m:[],x:[]};
for(var t=0;t<8;t++){G.h.push(el(p,'lab',t*w+.4,0,w-.5,4));G.h[t].style.textAlign='center';G.c.push([]);
for(var s=0;s<8;s++)(function(t,s){var d=el(p,'c',t*w+.3,4+s*h*.955,w-.5,h*.955-.8);d._n=el(d,'n');d._v=el(d,'v');d._dn=function(){var o=S.slots[t][s];if(!o)return;if(S.tracks[t].p===s&&S.tracks[t].q===-2)send({c:'stop',t:t});else send({c:'launch',t:t,s:s});};G.c[t].push(d);})(t,s);
(function(t){G.m.push(btn(p,'M',t*w+.3,89,w/2-.4,10.5,function(){send({c:'mute',t:t});}));G.x.push(btn(p,'■',t*w+w/2+.1,89,w/2-.4,10.5,function(){send({c:'stop',t:t});}));})(t);}
for(s=0;s<8;s++)(function(s){btn(p,'▶ '+(s+1),92.3,4+s*h*.955,7.3,h*.955-.8,function(){send({c:'scene',s:s});});})(s);
G.v=btn(p,'Real',92.3,89,7.3,10.5,function(){send({c:'variant'});});
}
function drawClips(){
for(var t=0;t<8;t++){var k=S.tracks[t];if(G.h[t].textContent!==k.n)G.h[t].textContent=k.n;cls(G.m[t],'b'+(k.m?' on':''));
for(var s=0;s<8;s++){var o=S.slots[t][s],d=G.c[t][s],on=k.p===s,q=k.q===s;
cls(d,'c'+(on?' play':'')+(q?' wait':''));
var bg=!o?'#1c1c1f':'hsl('+HUES[t]+',55%,'+(on?48:o.x?14:25)+'%)';if(d._bg!==bg){d._bg=bg;d.style.backgroundColor=bg;}
var n=o?o.n:'';if(d._n.textContent!==n)d._n.textContent=n;
var v=o&&o.v!==undefined?['REAL','CASI','PAREC.','LIBRE'][o.v]||'':'';if(d._v.textContent!==v)d._v.textContent=v;d._v.style.display=v?'block':'none';}}
G.v.style.display=S.variant?'block':'none';label(G.v,S.variant||'');
}
/* TECLAS: las notas de la escala, iluminadas; la tónica, más */
var K=null;
function inScale(n){return S.scale.indexOf(((n-S.tonic)%12+12)%12)>=0;}
/* Sonido: primero los del teclado y detrás los 16 pads. */
function names(){return S.tones.concat(S.pads);}
function pickSound(){return snd>0&&names()[snd]?snd:0;}
function play(n){var i=pickSound(),t=S.tones.length;send(i<t?{c:'tone',i:i,n:n}:{c:'note',p:i-t,n:n});}
function keyOf(p,n,c,x,w,y,h){var d=el(p,c,x,y,w,h);d._key=1;d._dn=function(){play(n);};var t=el(d,'kn');t.textContent=NOTES[n%12]+(n%12===0?(n/12-1):'');return d;}
function buildKeys(){
var p=$('main'),i,n,from=(oct+1)*12;
K={sig:keySig()};
btn(p,'− octava',.3,0,10,11,function(){oct=Math.max(0,oct-1);save('oct',oct);build();});
btn(p,'+ octava',10.8,0,10,11,function(){oct=Math.min(7,oct+1);save('oct',oct);build();});
var o=btn(p,'Solo escala',21.3,0,12,11,function(){only=only?0:1;save('only',only);build();});cls(o,'b'+(only?' on':''));
var l=el(p,'lab',34.5,2,20,9);l.textContent=NOTES[S.tonic]+' · '+S.scaleName;l.style.fontSize='15px';l.style.color='#37d070';
btn(p,'◀',55,0,6,11,function(){sound(-1);});var s=el(p,'lab',61.5,2.5,31,9);s.style.textAlign='center';s.style.fontSize='15px';s.style.color='#eee';s.textContent=names()[pickSound()];
btn(p,'▶',93.5,0,6,11,function(){sound(1);});
if(only){var ns=[];for(n=from;ns.length<15&&n<128;n++)if(inScale(n))ns.push(n);
for(i=0;i<ns.length;i++)keyOf(p,ns[i],'w in'+((ns[i]-S.tonic)%12===0?' to':''),i*100/ns.length,100/ns.length,14,85);return;}
var whites=[];for(n=from;whites.length<15&&n<128;n++)if(BLACK.indexOf(n%12)<0)whites.push(n);
var w=100/whites.length,c=function(n){return (inScale(n)?' in':'')+(((n-S.tonic)%12+12)%12===0?' to':'');};
for(i=0;i<whites.length;i++)keyOf(p,whites[i],'w'+c(whites[i]),i*w,w,14,85);
for(i=0;i<whites.length-1;i++)if(whites[i+1]-whites[i]===2)keyOf(p,whites[i]+1,'k'+c(whites[i]+1),(i+1)*w-w*.31,w*.62,14,52);
}
function sound(d){var i=pickSound(),a=names(),k=a.length;do{i=(i+d+k)%k;}while(!a[i]);snd=i;save('snd',i);build();play((oct+2)*12+S.tonic);}
function keySig(){return S.tonic+'|'+S.scale.join()+'|'+S.pads.join()+'|'+S.pitch.join();}
/* PADS: el 1 abajo a la izquierda */
var P=null;
function buildPads(){P=[];for(var i=0;i<16;i++)(function(i){var d=el($('main'),'c',(i%4)*25+.4,(3-Math.floor(i/4))*25+.5,24.2,24);d.style.backgroundColor='hsl('+HUES[i%8]+',55%,32%)';d._n=el(d,'n');d._n.style.fontSize='16px';d._dn=function(){send({c:'hit',p:i});};P.push(d);})(i);}
function drawPads(){for(var i=0;i<16;i++){var n=(i+1)+'  '+(S.pads[i]||'');if(P[i]._n.textContent!==n)P[i]._n.textContent=n;}}
/* Mezcla: la línea A-B o la red */
var M={sig:''};
function pos(e,x,y){var r=e.getBoundingClientRect();return [(x-r.left)/r.width,(y-r.top)/r.height];}
function buildMix(){
var p=$('mix');clear(p);M.auto=null;M.knob=null;
var many=S.xf>=0||S.net;$('main').style.bottom=(S.net?154:many?64:4)+'px';p.style.height=(S.net?150:many?60:0)+'px';if(!many)return;
M.auto=btn(p,'Solo',.5,8,9,S.net?40:84,function(){send({c:'auto'});});
var a=el(p,'',11,0,88,100);
if(S.net){a.style.left='25%';a.style.width='50%';}
var pt=function(d,x,y,r){d.style.left=(5+x*90)+'%';d.style.top=(S.net?14+y*72:50)+'%';d.style.width=d.style.height=(2*r)+'px';d.style.marginLeft=d.style.marginTop=(-r)+'px';d.style.lineHeight=(2*r)+'px';};
if(S.net){for(var i=0;i<S.net.nodes.length;i++){var n=S.net.nodes[i],d=el(a,'dot');d.textContent='ABCD'.charAt(n[0]);pt(d,n[1],n[2],16);}
a.style.background='#1c1c1f';a.style.borderRadius='8px';}
else{var l=el(a,'');l.id='line';l.style.cssText+='left:5%;width:90%;top:50%;height:8px;margin-top:-4px';
for(i=0;i<2;i++){d=el(a,'dot');d.textContent='AB'.charAt(i);pt(d,i*1.09-.045,0,13);}}
M.knob=el(a,'');M.knob.id='knob';M.pt=function(x,y){pt(M.knob,x,y,S.net?13:19);};
a._drag=function(x,y){var q=pos(a,x,y),u=(q[0]-.05)/.9;if(S.net){var v=(q[1]-.14)/.72;M.pt(Math.min(1,Math.max(0,u)),Math.min(1,Math.max(0,v)));send({c:'net',x:u,y:v});}else{u=Math.min(1,Math.max(0,u));M.pt(u,0);send({c:'xf',x:u});}};
M.area=a;
}
function drawMix(){
var sig=S.net?'n'+JSON.stringify(S.net.nodes):S.xf>=0?'x':'';if(sig!==M.sig){M.sig=sig;buildMix();}
if(M.auto)cls(M.auto,'b'+(S.auto?' go':''));
if(M.knob&&!M.area._held){if(S.net)M.pt(S.net.x,S.net.y);else M.pt(S.xf,0);}
}
function build(){clear($('main'));if(!S)return;if(view!=='clips')send({c:'open'});if(view==='clips')buildClips();else if(view==='keys')buildKeys();else buildPads();draw();}
function draw(){
if(!S)return;
var f=Math.round(S.bpm*10)/10+' BPM · '+S.key+(beat>=0?'  '+'●●●●'.slice(0,beat%4+1):'')+'\n'+S.title;if(T.info.textContent!==f){T.info.textContent=f;T.info.style.whiteSpace='pre';}
cls(T.play,'b'+(S.playing?' go':''));
for(var i=0;i<4;i++){cls(T.d[i],'b'+(S.deck===i?' on':'')+(S.decks[i]?'':' off'));label(T.d[i],'ABCD'.charAt(i)+(S.decks[i]?' '+S.decks[i]:''));}
for(var v in T.v)cls(T.v[v],'b'+(v===view?' on':''));
if(view==='clips')drawClips();else if(view==='pads')drawPads();else if(K.sig!==keySig()){build();return;}
drawMix();
}
/* Código y conexión */
function gate(m){$('gate').style.display=m===null?'none':'block';if(m!==null)$('msg').textContent=m;}
function buildGate(){var p=$('pad'),ks=['1','2','3','4','5','6','7','8','9','','0','←'];
for(var i=0;i<12;i++)if(ks[i])(function(k,i){var b=btn(p,k,(i%3)*33.5,Math.floor(i/3)*25,31,23,function(){if(k==='←')pin=pin.slice(0,-1);else if(pin.length<4)pin+=k;$('pin').textContent=pin;if(pin.length===4){tried=pin;pin='';send({c:'code',v:tried});}});b._t.style.cssText='font-size:20px;height:26px;margin-top:-12px';})(ks[i],i);}
function connect(){
var w=new WebSocket('ws://'+location.host+'/ws');ws=w;lastSeen=Date.now();
w.onopen=function(){tried=load('code','');if(tried){send({c:'code',v:tried});}else gate('Escribe el código que sale en el Mac');};
w.onmessage=function(e){lastSeen=Date.now();var m=JSON.parse(e.data);
if(m.t==='no'){$('pin').textContent='';hello=false;gate(m.wait?'Demasiados intentos: espera medio minuto':'Ese no es. Escribe el código que sale en el Mac');}
else if(m.t==='s'){S=m;if(!hello){hello=true;save('code',tried);gate(null);M.sig='';build();}else draw();}
else if(m.t==='b'){beat=m.b;draw();}};
w.onclose=function(){if(ws!==w)return;ws=null;hello=false;beat=-1;gate('Sin conexión con LoopGrid. Reintentando…');setTimeout(connect,1500);};
}
setInterval(function(){if(!ws||ws.readyState!==1)return;if(Date.now()-lastSeen>12000){ws.close();return;}if(hello)send({c:'ping'});else lastSeen=Date.now();},4000);
top_();buildGate();connect();
})();
</script></body></html>
"""##
}
