#if os(macOS)
extension SpatialRoom {
    static let index = #"""
    <!doctype html>
    <html lang="en"><meta charset="utf-8"><title>Study · Lutty</title>
    <style>
    body{margin:0;background:#182428;color:white;font:16px system-ui;overflow:hidden}
    aside{position:absolute;left:20px;top:20px;background:#102326ed;padding:18px;border-radius:14px}
    strong{color:#b8e5cf} p{margin:8px 0} canvas{touch-action:none;cursor:grab}
    </style>
    <aside><strong>Study · Generated mesh</strong>
    <p id="help">Loading… Open the folder with lutty-cli preview or serve it over HTTP.</p>
    <p id="info" role="status"></p><label>Light <input id="power" type="range" min="0" max="30" value="14"></label>
    <label><input type="checkbox" id="overlay"> Collision</label></aside>
    <script src="three.js"></script>
    <script src="physics.js"></script><script type="module" src="viewer.js"></script></html>
    """#

    // Project each pair of oriented footprints onto both sets of local axes.
    static let physics = #"""
    function studyPhysics(scene) {
      const player = scene.player, feet = scene.spawn.slice();
      const chair = scene.objects.find(o => o.id === 'chair');
      const solids = scene.objects.flatMap(o => o.colliders.map(b => ({o,b})));
      function rotate(x,z,a) {
        const c=Math.cos(a), s=Math.sin(a);
        return [x*c+z*s,z*c-x*s];
      }
      function world(o,b) {
        const [x,z]=rotate(b.center[0],b.center[2],o.yaw);
        return {x:x+o.position[0], y:b.center[1]+o.position[1], z:z+o.position[2],
                half:b.size.map(n=>n/2), yaw:o.yaw};
      }
      function overlaps(a,b) {
        if (Math.abs(a.y-b.y)>=a.half[1]+b.half[1]-1e-7) return false;
        for (const [p,q] of [[a,b],[b,a]]) {
          const [x,z]=rotate(p.x-q.x,p.z-q.z,-p.yaw);
          const c=Math.abs(Math.cos(p.yaw-q.yaw)), s=Math.abs(Math.sin(p.yaw-q.yaw));
          if (Math.abs(x)>=p.half[0]+c*q.half[0]+s*q.half[2]-1e-7 ||
              Math.abs(z)>=p.half[2]+s*q.half[0]+c*q.half[2]-1e-7) return false;
        }
        return true;
      }
      function ground(x,z) {
        let y=-Infinity;
        for (const {center:c,size:s,yaw} of scene.walkable) {
          const [u,v]=rotate(x-c[0],z-c[2],-yaw);
          if (Math.abs(u)<=s[0]/2 && Math.abs(v)<=s[2]/2) y=Math.max(y,c[1]+s[1]/2);
        }
        return y;
      }
      function clear() {
        const [x,y,z]=feet, r=player.radius, h=player.height;
        if (!isFinite(y)) return false;
        for (const {o,b} of solids) {
          const t=world(o,b), [w,height,d]=t.half;
          // A low step must also clear the rounded foot on the way off it.
          if (b.walkable && t.y+height <= y+0.18) continue;
          const [u,v]=rotate(x-t.x,z-t.z,-t.yaw);
          const dy=Math.max(0,Math.abs(y+h/2-t.y)-height-h/2+r);
          if (Math.hypot(Math.max(0,Math.abs(u)-w),dy,Math.max(0,Math.abs(v)-d))<r-1e-7) return false;
        }
        return true;
      }
      function valid(prop) {
        return clear() && prop.colliders.every(box=>{
          const a=world(prop,box);
          return solids.every(({o,b})=>o===prop || !overlaps(a,world(o,b)));
        });
      }
      function start() {
        feet[1]=ground(feet[0],feet[2]);
        return clear() ? feet : null;
      }
      function toggle(door) {
        if (!door?.movable || !door.hinge) return false;
        const old=door.yaw, angle=(door.open ? -1 : 1)*door.hinge*Math.PI/2;
        for (let i=1;i<=90;i++) {
          door.yaw=old+angle*i/90;
          if (!valid(door)) { door.yaw=old; return false; }
        }
        door.open=!door.open;
        return true;
      }
      function step(dx,dz,moving=false) {
        const prop=moving===true ? chair : moving;
        if (moving && (!prop?.movable || prop.hinge)) return;
        const p=prop ? prop.position : feet;
        for (const [axis,delta] of [[0,dx],[2,dz]]) {
          if (!delta) continue;
          const old=p.slice();
          p[axis]+=delta;
          p[1]=ground(p[0],p[2]);
          if (!isFinite(p[1]) || Math.abs(p[1]-old[1])>0.18 || (prop ? !valid(prop) : !clear()))
            p.splice(0,3,...old);
        }
      }
      return {feet,step,toggle,start};
    }
    """#

    static let viewer = #"""
    const {GLTFLoader} = THREE;
    const ui = id => document.getElementById(id);
    async function start() {
      const config = await (await fetch('scene.json')).json();
      const loader = new GLTFLoader();
      const [model,proxy,spots] = await Promise.all([
        loader.loadAsync(config.mesh), loader.loadAsync(config.collision),
        config.hotspots ? fetch(config.hotspots).then(r=>r.json()) : {}
      ]);
      const world = new THREE.Scene(), camera = new THREE.PerspectiveCamera(68,1,0.025,25);
      const renderer = new THREE.WebGLRenderer({antialias:true});
      const canvas = renderer.domElement;
      document.body.append(canvas);
      renderer.shadowMap.enabled = true;
      renderer.shadowMap.type = THREE.PCFSoftShadowMap;
      function resize() {
        camera.aspect = innerWidth/innerHeight;
        camera.updateProjectionMatrix();
        renderer.setSize(innerWidth,innerHeight);
      }
      resize();
      addEventListener('resize',resize);
      model.scene.traverse(m => { if (m.isMesh) m.castShadow = m.receiveShadow = true; });
      const wire = new THREE.MeshBasicMaterial({wireframe:true,color:0x54ffff});
      proxy.scene.traverse(m => { if (m.isMesh) m.material = wire; });
      const lamp = new THREE.PointLight(0xffedd2,14);
      lamp.position.fromArray(config.lamp ?? [-1,2.65,-1]);
      ui('power').step='any';
      ui('power').value=config.power ?? 14;
      lamp.castShadow = true;
      lamp.shadow.bias = -0.0003;
      lamp.shadow.mapSize.set(1024,1024);
      const entry = new THREE.PointLight(0xffefdc,config.entryPower ?? 6);
      entry.position.set(0,2.5,2.8);
      world.add(model.scene,proxy.scene,lamp,entry,new THREE.HemisphereLight(0xfff9ee,0xb0bbc9,1.35));
      const targets = [model.scene];
      const actors = config.objects.map(o=>{
        const mesh=model.scene.getObjectByName(o.id), collider=proxy.scene.getObjectByName(o.id);
        if (spots[o.id]) {
          const dot=new THREE.Mesh(new THREE.SphereGeometry(0.055),
            new THREE.MeshBasicMaterial({color:0xffc452}));
          const [lo,hi]=o.localBounds;
          dot.position.set((lo[0]+hi[0])/2,Math.min(hi[1]+0.1,1.8),hi[2]+0.08);
          mesh.add(dot);
        }
        return {o,mesh,collider};
      });
      let outline;
      const {feet,step,toggle} = studyPhysics(config);
      ui('help').textContent = 'WASD to walk · Drag to look · ' +
        (config.preset==='game' ? 'Click doors or select props and use arrows' : 'Click gold hotspots · Fixed furnishings');
      const keys = new Set();
      let yaw=0, pitch=-0.14, drag, selected=false;
      addEventListener('keydown',e=>{
        if (e.code.startsWith('Arrow') && selected) e.preventDefault();
        keys.add(e.code);
      });
      addEventListener('keyup',e=>keys.delete(e.code));
      addEventListener('blur',()=>{keys.clear();drag=null;});
      canvas.onpointerdown = e=>{
        canvas.setPointerCapture(e.pointerId);
        drag=[e.clientX,e.clientY,yaw,pitch];
      };
      canvas.onpointermove = e=>{
        if (!drag) return;
        yaw=drag[2]-(e.clientX-drag[0])*0.005;
        pitch=THREE.MathUtils.clamp(drag[3]-(e.clientY-drag[1])*0.005,-1.5,1.5);
      };
      canvas.onpointercancel = ()=>drag=null;
      canvas.onpointerup = e=>{
        if (!drag) return;
        const click=Math.hypot(e.clientX-drag[0],e.clientY-drag[1])<5;
        drag=null;
        if (!click) return;
        const ray=new THREE.Raycaster();
        ray.setFromCamera({x:2*e.clientX/innerWidth-1,y:1-2*e.clientY/innerHeight},camera);
        let hit=ray.intersectObjects(targets,true)[0]?.object;
        while (hit && !hit.userData.id) hit=hit.parent;
        const id=hit?.userData.id;
        const actor=actors.find(a=>a.o.id===id), o=actor?.o;
        if (outline) { world.remove(outline); outline.dispose(); outline=null; }
        selected=o?.movable && !o.hinge ? o : false;
        if (selected) {
          outline=new THREE.BoxHelper(actor.mesh,0xffc452);
          world.add(outline);
        }
        const blocked=o?.movable && o.hinge && !toggle(o);
        ui('info').textContent=blocked ? 'Door blocked' : (spots[id] || o?.name || '');
      };
      const clock=new THREE.Clock();
      function move(right,left,forward,back,speed,moving) {
        const x=Number(keys.has(right))-Number(keys.has(left));
        const z=Number(keys.has(back))-Number(keys.has(forward));
        const s=Math.sin(yaw), c=Math.cos(yaw);
        step((x*c+z*s)*speed,(z*c-x*s)*speed,moving);
      }
      renderer.setAnimationLoop(()=>{
        const dt=Math.min(clock.getDelta(),0.05);
        move('KeyD','KeyA','KeyW','KeyS',2*dt,false);
        if (selected) move('ArrowRight','ArrowLeft','ArrowUp','ArrowDown',dt,selected);
        for (const {o,mesh,collider} of actors) {
          if (!o.movable) continue;
          for (const node of [mesh,collider]) if (node) {
            node.position.fromArray(o.position);
            node.rotation.y=o.yaw;
          }
        }
        outline?.update();
        camera.position.fromArray(feet);
        camera.position.y+=config.player.eye;
        camera.rotation.set(pitch,yaw,0,'YXZ');
        lamp.intensity=Number(ui('power').value);
        proxy.scene.visible=ui('overlay').checked;
        renderer.render(world,camera);
      });
    }
    start().catch(error=>ui('info').textContent=error.message);
    """#
}
#endif
