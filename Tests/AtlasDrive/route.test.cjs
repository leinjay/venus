const {test} = require('node:test');
const assert = require('node:assert/strict');
const {streetPath,cityDemo,plannedTraffic,maneuverMarker} = require('../../VenusTools/Tools/atlas/Resources/AtlasDrive/route.js');
const near=(a,b)=>assert.ok(Math.abs(a-b)<1e-6, a+' != '+b);

test('northbound guidance extrapolates behind start, then turns east',()=>{
  const path=streetPath([[0,0,0],[30,0,-30],[200,170,-30]]);
  near(path.frame(-60).z,60);
  near(path.frame(10).yaw,0);
  near(path.frame(30).yaw,Math.PI/4);
  near(path.frame(110).yaw,Math.PI/2);
  near(path.frame(110).x,80);
  near(path.end,200);
});
test('rebasing between local route windows preserves pose and camera bearing',()=>{
  const samples=cityDemo();
  const full=streetPath(samples);
  for(let base=80;base<650;base+=80){
    const sliced=samples.filter(([d])=>d>=base-84&&d<base+435);
    const [,x,z]=sliced[0];
    const part=streetPath(sliced.map(([d,a,b])=>[d,a-x,b-z]));
    for(const offset of [-60,0,79,410]){
      const a=part.frame(base+offset,13), b=full.frame(base+offset,13);
      near(a.x+x,b.x);near(a.z+z,b.z);near(a.yaw,b.yaw);
    }
  }
  near(full.frame(660).yaw,-Math.PI/2);
});
test('short legs and sharp reversals keep finite tangents',()=>{
  const path=streetPath([[0,0,0],[1,0,1],[2,0,0]]);
  for(let d=-60;d<3;d+=.1)assert.ok(Object.values(path.frame(d)).every(Number.isFinite));
});

test('the nearest planned jam moves relative to actual progress and disappears after it',()=>{
  const sections=[['clear',200],['congested',100],['clear',200],['severe',100],['slow',400]];
  const start=plannedTraffic(sections,2000,1900);
  near(start.jam.ahead,300);near(start.jam.top,.8);
  assert.equal(start.current,'clear');
  const inside=plannedTraffic(sections,2000,1500);
  near(inside.jam.ahead,0);assert.equal(inside.current,'congested');
  near(plannedTraffic(sections,2000,1200).jam.ahead,200);
  assert.equal(plannedTraffic(sections,2000,750).jam,undefined);
  assert.deepEqual(plannedTraffic([],1000,900),{});
});
test('only real upcoming maneuver locations can produce floating turn markers',()=>{
  const s={turnAt:520,turn:'left',next:42};
  assert.equal(maneuverMarker(s,478),520);
  assert.equal(maneuverMarker(s,521),null);
  assert.equal(maneuverMarker(s,200),null);
  assert.equal(maneuverMarker({...s,turn:'straight'},470),null);
  assert.equal(maneuverMarker({...s,turnAt:-1000},470),null);
});

test('street band follows leg mileage and can refresh without a GPS advance',()=>{
  const {trafficPaint}=require('../../VenusTools/Tools/atlas/Resources/AtlasDrive/route.js');
  const samples=[['unknown',100],['clear',20],['slow',50],['congested',12],['severe',5]];
  const color=trafficPaint(samples);
  assert.equal(color(-1),null);
  assert.equal(color(99),'#8496ae');
  assert.equal(color(100),'#04ce81');
  assert.equal(color(120),'#ffc244');
  assert.equal(color(170),'#ff4945');
  assert.equal(color(182),'#aa173c');
  assert.equal(color(187),null);
  assert.equal(trafficPaint([['clear',200]])(182),'#04ce81');
  assert.equal(trafficPaint([])(150),null);
  assert.equal(trafficPaint(undefined)(10),null);
});
