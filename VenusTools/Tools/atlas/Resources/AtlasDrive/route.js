// Route samples are [metres along leg, east, south]. All coordinates are local.
function streetPath(samples) {
  const end = samples[samples.length - 1][0];
  function raw(s) {
    let l = 0, r = samples.length - 1;
    while (r - l > 1) {
      const m = (l + r) >> 1;
      if (samples[m][0] < s) l = m; else r = m;
    }
    const a = samples[l], b = samples[r];
    const t = (s - a[0]) / Math.max(0.001, b[0] - a[0]);
    return [a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t];
  }
  // A short symmetric filter rounds vertices without cutting across city blocks.
  function center(s) {
    const a = raw(s - 3), b = raw(s), c = raw(s + 3);
    return [(a[0] + 2*b[0] + c[0])/4, (a[1] + 2*b[1] + c[1])/4];
  }
  function frame(s, span=3) {
    const a = center(s - span), b = center(s + span);
    const [x,z] = center(s);
    const d = Math.hypot(b[0]-a[0], b[1]-a[1]);
    const yaw = d > 0.01 ? Math.atan2(b[0]-a[0], a[1]-b[1]) : 0;
    return {x,z,yaw,dx:Math.cos(yaw),dz:Math.sin(yaw)};
  }
  return {end, frame, center};
}
function cityDemo() {
  const points = [];
  let x=0,z=0;
  for (let d=-100; d<=1000; d+=2) {
    const angle = d<580 ? 0.1*Math.sin(d/35) : -Math.PI/2 * Math.min(1,(d-580)/40);
    points.push([d,x,z]);
    x+=2*Math.sin(angle); z-=2*Math.cos(angle);
  }
  return points;
}
// Shift the schematic road around the route, keeping the car on its measured
// path. The indicated lane is a turn option, never a GPS lane measurement.
function approachLayout(lanes,junction) {
  const half=lanes.length*1.72;
  const center=i=>-half+(i+.5)*3.44;
  const options=lanes.map((lane,i)=>lane.startsWith('*')?center(i):null).filter(v=>v!==null);
  const selected=options.sort((a,b)=>Math.abs(a)-Math.abs(b))[0]??0;
  function offset(d) {
    const away=Math.max(0,Math.abs(d-(junction-25))-25);
    const t=Math.max(0,1-away/Math.max(25,Math.abs(selected)*6));
    return -selected*t*t*(3-2*t);
  }
  return {half,center,offset};
}
if (typeof module !== 'undefined') module.exports = {streetPath,cityDemo,approachLayout};
