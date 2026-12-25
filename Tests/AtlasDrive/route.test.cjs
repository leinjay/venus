const {test} = require('node:test');
const assert = require('node:assert/strict');
const {streetPath,cityDemo,approachLayout} = require('../../VenusTools/Tools/atlas/Resources/AtlasDrive/route.js');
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

test('approach aligns with a marked turn lane and returns to the route',()=>{
  for(const count of [2,3,6,12]){
    const marks=Array(count).fill('through');
    marks[count-1]='*right';
    const layout=approachLayout(marks,200);
    near(layout.offset(180)+layout.center(count-1),0);
    near(layout.offset(20),0);
    near(layout.offset(340),0);
    assert.ok(layout.center(count-1)<layout.half);
  }
  near(approachLayout([],0).offset(10),0);
});
