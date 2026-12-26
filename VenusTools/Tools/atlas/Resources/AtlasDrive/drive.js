'use strict';
const $ = id => document.getElementById(id);
const host = window.webkit?.messageHandlers?.atlas;
const demo = window.atlasMode === 'demo' || (!host && window.atlasMode !== 'live');
const send = type => host?.postMessage(type);
$('view').classList.toggle('live', !demo);
$('view').classList.toggle('embedded', !!host);
function fail() {
  $('failure').hidden=false;
  $('hud').hidden=true;
  send('failed');
}
window.addEventListener('error',fail);
$('world').addEventListener('webglcontextlost',fail);

const T = THREE;
const scene = new T.Scene(), camera = new T.PerspectiveCamera(54, 1, 0.5, 580);
const renderer = new T.WebGLRenderer({canvas:$('world'),antialias:true,alpha:true,powerPreference:'low-power'});
renderer.setPixelRatio(Math.min(2,devicePixelRatio));
const hemi = new T.HemisphereLight(0xeaf5ff,0x687da6,1.8);
const key = new T.DirectionalLight(0xfff7ef,2.5);
key.position.set(8,15,5);
scene.add(hemi,key);
const city = new T.Group(), vehicle = new T.Group();
scene.add(city,vehicle);

function canvasTexture(size,draw) {
  const canvas = document.createElement('canvas');
  canvas.width=canvas.height=size;
  draw(canvas.getContext('2d'),size);
  const texture=new T.CanvasTexture(canvas);
  texture.colorSpace=T.SRGBColorSpace;
  return texture;
}
const halo = canvasTexture(128,(ctx,n)=>{
  const grad=ctx.createRadialGradient(n/2,n/2,0,n/2,n/2,n/2);
  grad.addColorStop(0,'white');grad.addColorStop(.6,'#ffffff86');grad.addColorStop(1,'#ffffff00');
  ctx.fillStyle=grad;ctx.fillRect(0,0,n,n);
});
function car() {
  const body=new T.MeshStandardMaterial({color:0xf1f6ff,metalness:.22,roughness:.28});
  const glass=new T.MeshStandardMaterial({color:0x152945,metalness:.28,roughness:.18});
  const trim=new T.MeshStandardMaterial({color:0x0f1725});
  const led=new T.MeshBasicMaterial({color:0x26eaff});
  const red=new T.MeshBasicMaterial({color:0xff3647});
  function part(material,x,y,z,w,h,l,r=.03) {
    const box=new T.Mesh(new T.RoundedBoxGeometry(w,h,l,2,r),material);
    box.position.set(x,y,z);vehicle.add(box);
    return box;
  }
  part(trim,0,.36,0,2.0,.38,4.35,.16);
  part(body,0,.78,0,2.2,.95,4.5,.31);
  part(glass,0,1.24,.07,1.97,.85,2.97,.42);
  part(body,0,1.65,.13,1.82,.14,2.16,.07);
  part(glass,0,1.727,.09,1.52,.035,1.76);
  part(glass,0,1.3,1.51,1.8,.12,.81).rotation.x=.78;
  part(body,0,1.63,1.23,1.92,.1,.29);
  part(trim,0,.88,2.21,2.02,.2,.12);
  part(led,0,.88,2.29,1.84,.079,.04);
  part(trim,0,.41,2.13,2,.21,.25,.07);
  part(glass,0,.64,2.26,.55,.16,.03);
  for(const side of [-1,1]) {
    part(body,1.13*side,1.16,-.85,.24,.15,.32,.06);
    part(body,.96*side,1.27,1.4,.14,.12,.89).rotation.x=.8;
    part(red,.89*side,.89,2.3,.32,.14,.06);
    for (const axle of [-1.4,1.4]) part(trim,.98*side,.4,axle,.29,.78,.78,.14);
  }
  const glow=new T.MeshBasicMaterial({map:halo,color:0x15ffd8,transparent:true,depthWrite:false,blending:T.AdditiveBlending});
  for (const [mat,h,w,l] of [[glow,.17,7,8],[new T.MeshBasicMaterial({map:halo,color:0x061120,transparent:true,depthWrite:false}),.18,3.6,6.3]]) {
    const pad=new T.Mesh(new T.PlaneGeometry(w,l),mat);
    pad.rotation.x=-Math.PI/2;pad.position.y=h;vehicle.add(pad);
  }
  return {body,led,glow};
}
const paint=car();
vehicle.scale.setScalar(.76);
let ribbon, ribbonStart, features=[];
let state, path, themeKey, chunk, signals=[], lastPaint=0;
let playing=demo && !matchMedia('(prefers-reduced-motion: reduce)').matches;
let frameID, previousTime, distance=0, from=0, start=0, duration=0;
let night, wet, snow, fog, roadColor, guide, accent;
const color = c=> new T.Color(c);

function applyTheme(s) {
  night=s.night; wet=['雨','雷雨'].includes(s.sky); snow=s.sky==='雪'; fog=s.sky==='雾';
  guide=s.guide; accent=s.glow;
  roadColor=night ? (wet?0x2a3751:0x364561) : (wet?0x586d83:0x7e8fa1);
  const sky=s.horizon || (night ? (wet?'#202748':'#0b1756') : (s.warm?'#fe9677':'#519eee'));
  const mist=night ? (fog||snow?'#617399':'#26365f') : (s.warm?'#ffdcc2':'#c1dbf3');
  $('view').style.background='linear-gradient('+sky+','+mist+' 29%,'+mist+')';
  $('haze').style.opacity=night?1:.3;
  $('turn').style.background='linear-gradient(110deg,'+s.panel+'f5,#080f1ce6)';
  scene.fog=new T.Fog(mist, fog?20:48, fog?140:wet||snow?240:365);
  hemi.intensity=night?1.6:2.2;
  key.color.set(s.warm?0xffca8a:0xecf6ff);key.intensity=wet?1.3:2.15;
  paint.body.color.set(s.car);paint.body.roughness=wet?.13:.3;
  paint.led.color.set(accent);paint.glow.color.set(guide);
  $('weather').style.backgroundImage=snow?'radial-gradient(circle,#fff9 1px,transparent 1.5px)':wet?'linear-gradient(106deg,transparent 48%,#d3f2ff42 49%,transparent 51%)':'none';
  $('weather').style.backgroundSize=snow?'33px 41px':'23px 19px';
  $('weather').style.maskImage='linear-gradient(black,transparent 64%)';
}

// Road triangles and facades share one opaque batch. No nodes per dash or window.
function buildWorld(base) {
  while(city.children.length) {
    const item=city.children[0];city.remove(item);item.geometry.dispose();item.material.dispose();
  }
  signals=[];$('signals').replaceChildren();
  const baseLayer={vertices:[],colors:[]}, routeLayer={vertices:[],colors:[]};
  let layer=baseLayer;
  const cache=new Map();
  const offsets=[];
  function quad(a,b,c,d,hex) {
    if(!cache.has(hex)) cache.set(hex,color(hex));
    const ink=cache.get(hex);
    for(const p of [a,b,c,a,c,d]) {
      layer.vertices.push(p[0],p[1],p[2]); layer.colors.push(ink.r,ink.g,ink.b);
    }
  }
  const pos=(f,r,h,along=0)=>[f.x+f.dx*r+f.dz*along,h,f.z+f.dz*r-f.dx*along];
  function strip(f,g,l,r,h,ink) {quad(pos(f,l,h),pos(f,r,h),pos(g,r,h),pos(g,l,h),ink)}
  function patch(f,l,r,a,b,h,ink) {quad(pos(f,l,h,a),pos(f,r,h,a),pos(f,r,h,b),pos(f,l,h,b),ink)}
  const paintTraffic=trafficPaint(state.streetTraffic);
  const startAt=base-60, finish=Math.min(path.end,base+410);
  const white=night?0xc7d4ea:0xf7f6f0;
  const edge=night?0x627292:0xd0d7db;
  const ground=night?0x202535:snow?0xe0eaf4:0xa7bbbf;
  const amber=night?0xe7ba62:0xfde06f;
  const left=-15.5,right=6.8;
  // Pavement, curb reflectors and street lighting provide moving depth cues
  // even where we have no surveyed lane count or signal data.
  function verge(f,g,r,d) {
    const side=Math.sign(r),kerb=r+side*.32;
    quad(pos(f,r,0),pos(g,r,0),pos(g,r,.18),pos(f,r,.18),night?0x19263c:0x738697);
    strip(f,g,r,kerb,.18,d%8===0?(night?0x95bce1:0xe1eaf0):edge);
    strip(f,g,kerb,r+side*3,.16,night?0x2b374e:0xa9b8c4);
    if(d%28!==0)return;
    const pole=r+side*1.3,tip=pole-side*1.65;
    const steel=night?0x425b80:0x6f8294;
    const bulb=night?0xffe5b1:0xf0f5ff;
    quad(pos(f,pole-.07,.16),pos(f,pole+.07,.16),pos(f,pole+.07,6),pos(f,pole-.07,6),steel);
    quad(pos(f,pole,5.85),pos(f,pole,6),pos(f,tip,6.46),pos(f,tip,6.31),steel);
    patch(f,tip-side*.48,tip+side*.38,-.23,.23,6.32,bulb);
    quad(pos(f,tip-side*.48,6.3),pos(f,tip+side*.38,6.3),pos(f,tip+side*.38,6.47),pos(f,tip-side*.48,6.47),bulb);
    if(night)patch(f,pole-.14,pole+.14,-.17,.17,.21,0x81e2ff);
  }
  const intersection = d=> demo ? Math.round((d-24)/102)*102+24 : Infinity;
  const roadSamples=[];
  const mid=path.frame(base);
  patch(mid,-550,550,-550,550,-.4,ground);
  function arrows(f,r,turn) {
    patch(f,r-.1,r+.1,-1.7,.62,.14,white);
    if (!turn) {
      quad(pos(f,r-.52,.14,.3),pos(f,r,.14,1.68),pos(f,r+.52,.14,.3),pos(f,r,.14,.58),white);
    } else {
      patch(f,r+.72*turn,r,.5,.74,.14,white);
      quad(pos(f,r+.64*turn,.14,.03),pos(f,r+1.2*turn,.14,.62),pos(f,r+.64*turn,.14,1.21),pos(f,r+.64*turn,.14,.65),white);
    }
  }
  // Vector features come from the offline spatial index in local metres.
  // Only demo mode creates a fictional boulevard or skyline.
  function neighborhood() {
    const {offsetX,offsetZ,showLanes}=state;
    const approach=state.approach||[];
    const projected=(x,z)=>({x:x+offsetX,z:z+offsetZ});
    function polyline(points) {
      return points.map((p,i)=>{
        const a=points[Math.max(0,i-1)],b=points[Math.min(points.length-1,i+1)];
        const len=Math.hypot(b.x-a.x,b.z-a.z)||1;
        return {...p,dx:(a.z-b.z)/len,dz:(b.x-a.x)/len};
      });
    }
    function street(points,width,count) {
      const line=polyline(points);
      const half=width/2;
      let distance=0;
      for(let i=1;i<line.length;i++){
        const a=line[i-1],b=line[i];
        const length=Math.hypot(a.x-b.x,a.z-b.z);
        if(!length)continue;
        strip(a,b,-half-.55,half+.55,-.07,edge);
        strip(a,b,-half,half,0,roadColor);
        if(!showLanes||count<2)continue;
        const yaw=Math.atan2(b.x-a.x,a.z-b.z);
        const start={x:a.x,z:a.z,dx:Math.cos(yaw),dz:Math.sin(yaw)};
        // Keep dashes continuous over OSM vertices, clip very long segments to view.
        const at=(a.x*-start.dz+a.z*start.dx);
        const lower=Math.max(0,at-450),upper=Math.min(length,at+450);
        for(let t=Math.floor((distance+lower)/6)*6-distance;t<upper;t+=6) {
          const head=Math.max(t,0),tail=Math.min(length,t+2.25);
          if(tail<=head)continue;
          for(let lane=1;lane<count;lane++){
            const r=-half+lane*width/count;
            patch(start,r-.065,r+.065,head,tail,.032,white);
          }
        }
        distance+=length;
      }
    }
    function polygon(points,kind,height) {
      const contour=points.slice(0,-1).map(p=>new T.Vector2(p.x,p.z));
      if(contour.length<3)return;
      const roof=kind===0?(night?0x3a5272:0xd4dfe7):kind===2?(night?0x153f65:0x64b9dc):(night?0x19403c:0x8aca97);
      const point=i=>[points[i].x,height,points[i].z];
      for(const [a,b,c] of T.ShapeUtils.triangulateShape(contour,[]))
        quad(point(a),point(b),point(c),point(c),roof);
      if(kind!==0)return;
      for(let i=1;i<points.length;i++) {
        const a=points[i-1],b=points[i];
        const length=Math.hypot(a.x-b.x,a.z-b.z);
        if(length<.01)continue;
        const side=Math.abs(b.x-a.x)>Math.abs(b.z-a.z);
        const facade=night?(side?0x243354:0x182540):(side?0x95acc0:0xb4c7d2);
        quad([a.x,-.4,a.z],[b.x,-.4,b.z],point(i),point(i-1),facade);
        // Window bands are decoration; heights without a survey use a low block.
        if(length<3 || Math.hypot(a.x-center.x,a.z-center.z)>220)continue;
        for(let y=2.1;y<Math.min(40,height-1);y+=3.2){
          const ink=night?((i+Math.round(y))%7===0?0x9a8766:0x384e72):0x7695af;
          for(const sign of [-.035,.035]){
            const dx=(b.z-a.z)/length*sign,dz=(a.x-b.x)/length*sign;
            quad([a.x+dx,y,a.z+dz],[b.x+dx,y,b.z+dz],[b.x+dx,y+.68,b.z+dz],[a.x+dx,y+.68,a.z+dz],ink);
          }
        }
      }
    }
    const center=path.frame(base);
    for(const row of features) {
      const [kind,dm,count]=row;
      const points=[];
      let minX=Infinity,minZ=Infinity,maxX=-Infinity,maxZ=-Infinity;
      for(let j=4;j<row.length;j+=2) {
        const p=projected(row[j],row[j+1]);
        minX=Math.min(minX,p.x);minZ=Math.min(minZ,p.z);
        maxX=Math.max(maxX,p.x);maxZ=Math.max(maxZ,p.z);
        points.push(p);
      }
      if(maxX<center.x-440 || minX>center.x+440 || maxZ<center.z-440 || minZ>center.z+440)continue;
      if(kind===1)street(points,dm/10,count);
      else polygon(points,kind,kind===0?(dm?dm/10:6):kind===2?-.16:-.21);
    }
    if(!showLanes||approach.length<2||!state.lanes.length)return;
    const line=polyline(approach.map(([x,z])=>projected(x,z)));
    for(let i=1;i<line.length;i++){
      const a=line[i-1],b=line[i];
      for(let j=0;j<state.lanes.length;j++){
        const mark=state.lanes[j],r=(j+.5-state.lanes.length/2)*3.15;
        if(mark.startsWith('*'))strip(a,b,r-1.5,r+1.5,.047,night?0x126964:0x498a89);
        if(i===line.length-1 || i===line.length-3) {
          for(const direction of mark.replace('*','').split('|')){
            if(['left','right','through'].includes(direction))arrows(a,r,direction==='left'?-1:direction==='right'?1:0);
          }
        }
      }
    }
  }
  if(!demo)neighborhood();
  for(let d=startAt; d<finish; d+=2) {
    const routeA=path.frame(d),routeB=path.frame(Math.min(finish,d+2));
    const f=routeA,g=routeB;
    if(d%6===0) roadSamples.push(f);
    const cross=intersection(d), gap=Math.abs(d+1-cross);
    if(demo)strip(f,g,left,right,0,roadColor);
    // A schematic corridor follows only the matched route during loading.
    // Never infer road edges, lane counts or junctions from the route line.
    else if(!features.length) {
      strip(f,g,-5.6,5.6,0,roadColor);
    }
    if(demo && gap>9) {
      for(const r of [left,right]) {
        verge(f,g,r,d);
        const outer=r+(r<0?-2.9:2.9);
        strip(f,g,r,outer,.006,night?0x2c3448:0xa4b4be);
        strip(f,g,r-.11,r+.11,.02,edge);
      }
      for(const x of [-5.25,-4.96]) strip(f,g,x,x+.11,.044,amber);
      for(const x of [-12.2,-8.7,-1.72,1.72]) if(d%6===0) strip(f,g,x,x+.12,.045,white);
      strip(f,g,5.12,5.23,.044,white);
      if(d===cross-18 || d===cross-38) for(const k of [-1,0,1]) arrows(f,k*3.45,k<0?-1:0);
    }
    if(d===cross) {
      patch(f,-85,85,-8,8,.016,roadColor);
      for(const side of [-1,1]) {
        for(let i=-15;i<6.5;i+=.84) patch(f,i,i+.4,side*8,side*10.8,.05,white);
        for(let i=-7;i<=7;i+=.8) patch(f,side===1?7:-18,side===1?10:-15,i,i+.39,.05,white);
        patch(f,left,right,side*11.25,side*11.5,.05,white);
      }
      const el=document.createElement('div');
      el.innerHTML='<div class="lamp"></div><div class="timer"><b>↑</b><span></span></div>';
      $('signals').append(el);
      signals.push({d,point:new T.Vector3(...pos(f,-1.25,2.7,2)),el});
      const sign=document.createElement('div');
      sign.innerHTML='<svg class="monitor" viewBox="0 0 24 24"><path d="M3 7h13v10H3z M17 10l5-3v10l-5-3z" transform="rotate(24 12 12)"/></svg>';
      $('signals').append(sign);
      signals.push({d:d+28,point:new T.Vector3(...pos(path.frame(d+28),-3,4)),el:sign});
    }
    // A luminous ribbon lies above the markings, with perspective-correct edges.
    layer=routeLayer;
    offsets.push(layer.vertices.length/3);
    strip(f,g,-1.65,1.65,.082,night?0x146c70:0x418998);
    strip(f,g,-.86,.86,.105,paintTraffic(d+1)||guide);
    strip(f,g,-.88,-.8,.11,accent);
    strip(f,g,.8,.88,.11,accent);
    // Distance ticks sit inside the navigation ribbon, not on unverified lanes.
    if(!demo && d%6===0) {
      for(const side of [-1,1])strip(f,g,side*1.38,side*1.48,.098,night?0x6ac8c2:0xb6e1da);
    }
    if (d%24===0 && (demo || !state.approach?.length || d<state.junction-50 || d>state.junction)) {
      for(const direction of [-1,1]) {
        quad(pos(f,0,.126,.3),pos(f,.63*direction,.126,-.46),pos(f,.63*direction,.126,-.87),pos(f,0,.126,-.1),night?0xebfff9:0xe0fffe);
      }
    }
    layer=baseLayer;
  }

  // Skyline blocks are scenery. Leave a clear sight corridor on bends.
  if(demo)for(let i=Math.floor(startAt/23); i*23<finish;i++) {
    const d=i*23;
    if(Math.abs(intersection(d)-d)<17) continue;
    const f=path.frame(d,8);
    for(const side of [-1,1]) {
      let seed=Math.imul(i+12523,731)+side;
      function rand(){seed=(Math.imul(seed,1664525)+1013904223)>>>0;return seed/4294967296}
      const near=(side===1?right:left)+side*(5+rand()*5);
      const far=near+side*(11+rand()*6);
      const radius=7+rand()*3.8;
      const top=10+Math.floor(rand()*16)*3;
      const [x,,z]=pos(f,(near+far)/2,0);
      const clearance=Math.max(14,Math.hypot(radius,(far-near)/2)+2);
      if (roadSamples.some(p=>Math.hypot(x-p.x,z-p.z)<clearance)) continue;
      const facade=night?[0x1a2135,0x18253e,0x192c4b,0x252a40]:[0x98b1ca,0xa4bac8,0x879eba,0xc4cfd2];
      const color=facade[Math.floor(rand()*4)];
      function wall(r1,r2,a,b,low,high,ink) {
        quad(pos(f,r1,low,a),pos(f,r2,low,b),pos(f,r2,high,b),pos(f,r1,high,a),ink);
      }
      wall(near,near,-radius,radius,0,top,color);
      wall(far,far,-radius,radius,0,top,color);
      const shop=near-side*.1;
      wall(shop,shop,-radius,radius,.2,3.7,night?0x101c33:0x567088);
      wall(shop,shop,-radius,radius,3.65,3.85,night?0x6680a7:0xd8e8f4);
      for(let j=-radius+.45;j<radius-1.7;j+=2.2)
        wall(shop-side*.02,shop-side*.02,j,j+1.8,.65,3.1,night?(rand()<.23?0xd1ad7a:0x384e70):0x8fb9d0);
      for(const j of [-radius,radius]) wall(near,far,j,j,0,top,night?0x121c33:0x7890a6);
      patch(f,near,far,-radius,radius,top,night?0x384762:0xd9e1e9);
      for(let y=4.6;y<Math.min(top-1,36);y+=3.2) {
        const edge=near-side*.055;
        wall(edge,edge,-radius,radius,y,y+.2,night?0x425473:0xd3e2ef);
        const lit=night?0xb89d74:0x7894a9;
        const dim=night?0x293c5e:0x63819c;
        for(let j=0;j<5;j++) {
          const k=-radius+j*radius*.4;
          const glass=rand()<.13?lit:dim;
          wall(edge,edge,k+.3,k+radius*.38,y+.46,y+1.8,glass);
          const v=near+(far-near)*j/5;
          wall(v,v+(far-near)*.18,-radius-.05,-radius-.05,y+.46,y+1.8,rand()<.1?lit:dim);
        }
      }
    }
  }
  for(const {vertices,colors} of [baseLayer,routeLayer]) {
    const mesh=new T.BufferGeometry();
    mesh.setAttribute('position',new T.Float32BufferAttribute(vertices,3));
    mesh.setAttribute('color',new T.Float32BufferAttribute(colors,3));
    city.add(new T.Mesh(mesh,new T.MeshBasicMaterial({vertexColors:true,side:T.DoubleSide})));
    if(vertices===routeLayer.vertices)ribbon=mesh;
  }
  ribbonStart=d=>offsets[Math.max(0,Math.floor((d-startAt)/2))]??routeLayer.vertices.length/3;
}

const symbols={left:'↰',right:'↱',slight_left:'↖',slight_right:'↗',through:'↑',reverse:'↶',merge_to_left:'↖',merge_to_right:'↗',sharp_left:'↰',sharp_right:'↱'};
function hud(s) {
  $('mode').textContent=demo?'模拟驾驶':features.length?'城市 3D':'路线 3D · 加载中';
  $('attribution').hidden=!features.length;
  $('instruction').textContent=s.instruction;
  $('arrow').style.transform=s.turn==='right'?'scaleX(-1)':s.turn==='slightRight'?'rotate(45deg)':s.turn==='slightLeft'?'rotate(-45deg)':'none';
  const arrows={straight:'<path fill="currentColor" d="M20 45V19H7L24 2L41 19H28V45Z"/>',reverse:'<path d="M37 44V18A12 12 0 0 0 13 18V27M3 20L13 30L23 20" stroke="currentColor" fill="none" stroke-width="6"/>'};
  arrows.slightRight=arrows.slightLeft=arrows.straight;
  arrows.flag='<path fill="currentColor" d="M8 45V4h32l-6 11 6 11H13v19z"/>';
  arrows.circle='<path d="M25 45V38A15 15 0 1 1 39 21M30 15L39 23L47 14" stroke="currentColor" stroke-width="5" fill="none"/>';
  $('arrow').innerHTML=arrows[s.turn]||'<path d="M39 42V23Q39 15 30 15H17V6L2 18L17 30V21H29Q32 21 32 25V42Z" fill="currentColor"/>';
  if(!demo) {
    $('wayArrow').innerHTML=$('arrow').innerHTML;
    $('wayArrow').style.transform=$('arrow').style.transform;
    $('waypoint').querySelector('span').textContent=Math.round(s.next)+' 米';
  }
  $('lanes').replaceChildren();
  for(const text of s.lanes) {
    const el=document.createElement('span');
    el.className=text.startsWith('*')?'on':'';
    el.textContent=text.replace('*','').split('|').map(a=>symbols[a]||'').join('')||'│';
    $('lanes').append(el);
  }
  $('lanes').style.fontSize=Math.min(32,(Math.min(282,$('view').clientWidth*.72)-24-5*s.lanes.length)/Math.max(1,s.lanes.join('').split('|').length+s.lanes.length-1))+'px';
  if(demo)$('lanes').insertAdjacentHTML('beforeend','<em>可<br>变</em>');
  $('value').textContent=s.speed<0?'—':Math.round(s.speed*3.6);
  $('secondary').textContent=demo?'25~40':s.sky||s.phase;
  $('small').textContent=demo?'绿波车速':s.festival||s.phase;
  $('small').hidden=!demo&&!s.sky&&!s.festival;
  if(!demo) $('road').textContent=s.road;
  const plan=demo?{gradient:s.traffic,jam:{ahead:1900,top:.67}}:plannedTraffic(s.sections,s.total,s.remaining);
  $('track').style.background=plan.gradient||'linear-gradient(#04d1a0,#00a2c9)';
  const trafficTitle=s.refreshed?'路况':'规划路况';
  $('scale').textContent=demo||!plan.gradient?'全程':trafficTitle;
  const label={clear:'畅通',slow:'缓行',congested:'拥堵',severe:'严重拥堵'}[plan.current];
  $('conditions').hidden=!label;
  if(label){
    $('conditions').textContent=trafficTitle;
    const b=document.createElement('b');b.textContent=label;$('conditions').append(b);
  }
  const jam=plan.jam;
  $('jam').hidden=!jam;
  if(jam){
    const meters=Math.round(jam.ahead);
    $('jam').querySelector('span').textContent=meters===0?'当前':meters<1000?meters+'米':(meters/1000).toFixed(1)+'km';
    $('jam').style.top=(jam.top*100)+'%';
    $('jam').style.right=demo?'-9px':'22px';
  }
  $('progress').style.top=Math.max($('mode').offsetTop+45,innerHeight*.215)+'px';
  metrics(s.next,s.remaining/s.total);
  positionSpeed();
}
function positionSpeed() {
  // iOS can apply the safe inset after the first paint, before the next GPS fix.
  $('view').style.setProperty('--speedTop','calc(var(--top) + '+($('turn').offsetHeight+18)+'px)');
}
function metrics(m,remaining) {
  $('meters').textContent=m>=1000?(m/1000).toFixed(1):Math.max(0,Math.round(m));
  $('unit').textContent=m>=1000?'公里':'米';
  const ratio=Math.max(0,Math.min(1,remaining))*100+'%';
  $('position').style.top=$('passed').style.top=ratio;
}
function setState(s) {
  const changed=!state || state.key!==s.key;
  if(!demo) {
    if(JSON.stringify(s.streetTraffic)!==JSON.stringify(state?.streetTraffic))chunk=null;
    if(s.features)features=s.features;
    else if(state?.areaKey!==s.areaKey)throw new Error('Missing local street tile');
    if(state?.areaKey!==s.areaKey || state?.showLanes!==s.showLanes)chunk=null;
  }
  const t=performance.now();
  const delta=s.progress-distance;
  const gap=changed?0:s.time-state.time;
  const theme=[s.night,s.sky,s.phase,s.festival].join('/');
  if(changed||themeKey!==theme||state.lanes.join()!==s.lanes.join()||s.junction!==state.junction)chunk=null;
  if(changed || chunk===null || s.base!==state.base)path=streetPath(s.points);
  if(themeKey!==theme) {applyTheme(s);themeKey=theme}
  state=s;
  if(changed||gap<=0||gap>3||Math.abs(delta)>60||s.reduce)distance=s.progress;
  from=distance;start=t;duration=Math.min(1300,Math.max(160,gap*1000));
  $('hud').hidden=false;
  hud(s);
  if(!frameID)tick(t);
}
function resize() {
  const w=$('view').clientWidth,h=$('view').clientHeight;
  if(!w||!h)return;
  renderer.setSize(w,h,false);
  camera.aspect=w/h;camera.fov=w>h?48:54;camera.updateProjectionMatrix();
  if(state){hud(state);if(!frameID)tick(performance.now())}
}
// Project a real maneuver into the scene. Hide it when behind the camera,
// beyond the current window, or overlapping the fixed turn panel.
const markerPoint=new T.Vector3();
function updateWaypoint() {
  const el=$('waypoint');
  const at=maneuverMarker(state,distance);
  if(at===null || at>path.end){el.hidden=true;return}
  const f=path.frame(at);
  const p=markerPoint.set(f.x,.5,f.z).project(camera);
  const w=$('view').clientWidth,h=$('view').clientHeight;
  const x=(p.x+1)*w*.5,y=(1-p.y)*h*.5;
  el.hidden=p.z>=1 || x<60 || x>w-65 || y<$('turn').offsetTop+$('turn').offsetHeight+77 ||
    (x<135 && y<$('speed').offsetTop+$('speed').offsetHeight+70) || y>h*.73;
  if(!el.hidden)el.style.transform='translate('+x+'px,'+(y-23)+'px) translate(-50%,-100%)';
}
function tick(t) {
  frameID=0;
  if(!state)return;
  if(demo) {
    if(playing && previousTime)distance+=Math.max(0,Math.min(.08,(t-previousTime)*.001))*state.speed;
    if(distance>670)distance=0;
  } else {
    distance=from+(state.progress-from)*Math.min(1,Math.max(0,(t-start)/duration));
  }
  previousTime=t;
  const next=demo?Math.floor(distance/80)*80:state.base;
  if(chunk!==next) {chunk=next;buildWorld(chunk)}
  ribbon.setDrawRange(ribbonStart(distance),Infinity);
  const f=path.frame(distance,6), eye=path.frame(distance,13);
  vehicle.position.set(f.x,.2,f.z); vehicle.rotation.y=-f.yaw;
  const horizontal=camera.aspect>1;
  const back=horizontal?20:25;
  camera.position.set(f.x-eye.dz*back,horizontal?10.5:13.6,f.z+eye.dx*back);
  camera.rotation.order='YXZ';
  // Use the same chase camera in both modes, allowing clearance on short phones.
  camera.rotation.set(horizontal?-.36:innerHeight<760?-.295:-.233,-eye.yaw,0);
  renderer.render(scene,camera);
  if(!demo)updateWaypoint();
  if(!lastPaint)send('ready');
  lastPaint=t;
  if(demo) {
    metrics(distance<605?605-distance:1500-distance, .875-distance/14400);
    $('lanes').hidden=distance>=605;
    if(state.pastTurn!==(distance>=605)) {
      state.pastTurn=distance>=605;
      $('arrow').innerHTML=state.pastTurn?'<path fill="white" d="M20 45V19H7L24 2L41 19H28V45Z"/>':'<path d="M39 42V23Q39 15 30 15H17V6L2 18L17 30V21H29Q32 21 32 25V42Z" fill="currentColor"/>';
    }
    $('arrival').textContent=((12600-distance)/1000).toFixed(1)+' 公里　'+Math.ceil(32-distance/450)+' 分钟';
    $('road').innerHTML=distance<605?'江苏路<b>绿波路段</b>':'世纪路';
    const nearest=signals.find(sig=>sig.d-distance>0 && sig.el.querySelector('.timer'));
    for(const item of signals){
      const p=item.point.clone().project(camera);
      const visible=item.d-distance<160 && p.z<1 && p.y>-.46 && p.y<.55 && Math.abs(p.x)<.9;
      item.el.hidden=!visible;
      if(!visible)continue;
      const scale=Math.min(1,Math.max(.42,52/(item.d-distance+28)));
      item.el.style.transform='translate('+(p.x+1)*$('view').clientWidth*.5+'px,'+(1-p.y)*$('view').clientHeight*.5+'px) scale('+scale+')';
      const timer=item.el.querySelector('.timer');
      if(timer){
        timer.hidden=item!==nearest;
        if(!timer.hidden)timer.querySelector('span').textContent=Math.ceil(44+(item.d-distance)/state.speed);
      }
    }
  }
  if((demo&&playing)||(!demo&&distance!==state.progress&&t-start<duration))frameID=requestAnimationFrame(tick);
}

resize();
window.addEventListener('resize',resize);
new ResizeObserver(positionSpeed).observe($('turn'));
if(demo){
  let theme=0;
  function preview() {
    const night=theme!==1;
    setState({key:'sample',points:cityDemo(),progress:distance,base:0,time:0,sky:['晴','晴','雨','雪'][theme],phase:night?'夜间':'日间',
      car:'#e8efff',glow:'#47ffde',panel:'#0c1223',guide:night?'#06e3be':'#009a81',night,
      next:605-distance,remaining:12600,total:14400,speed:9.4,turn:'left',instruction:'',
      lanes:['left','*through','*through'],traffic:'linear-gradient(#00bc70 39%,#f6c129 39% 44%,#0bc17d 44% 62%,#f5b923 62% 68%,#fe4437 68% 71%,#03c787 71%)'});
    $('pause').setAttribute('aria-label',playing?'暂停模拟':'继续模拟');
    $('change').textContent=['夜景','白天','雨夜','雪夜'][theme];
    $('eta').textContent='15:33 到达 · 模拟数据';
    $('pause').textContent=playing?'Ⅱ':'▶';
  }
  $('pause').onclick=()=>{playing=!playing;previousTime=0;preview()};
  $('restart').onclick=()=>{distance=0;previousTime=0;preview()};
  $('change').onclick=()=>{theme=(theme+1)%4;preview()};
  preview();
} else {
  window.atlasUpdate=setState;
  send('loaded');
}
