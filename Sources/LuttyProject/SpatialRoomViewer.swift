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
    <p id="help">Loading… Serve over HTTP with internet access for Three.js.</p>
    <p id="info" role="status"></p><label>Light <input id="power" type="range" min="0" max="30" value="14"></label>
    <label><input type="checkbox" id="overlay"> Collision</label></aside>
    <script type="importmap">
    {"imports":{"three":"https://cdn.jsdelivr.net/npm/three@0.170.0/build/three.module.js",
    "three/addons/":"https://cdn.jsdelivr.net/npm/three@0.170.0/examples/jsm/"}}
    </script>
    <script src="physics.js"></script><script type="module" src="viewer.js"></script></html>
    """#

    // Fixed upright capsule against boxes. The chair uses a square footprint instead.
    static let physics = #"""
    function studyPhysics(scene) {
      const player = scene.player;
      const chair = scene.objects.find(o => o.id === 'chair');
      const solids = scene.objects.flatMap(o => o.colliders.map(b => ({o,b})));
      function gap(a, b, half) { return Math.max(0, Math.abs(a-b)-half); }
      function ground(x,z) {
        let y = -Infinity;
        for (const {center:c,size:s} of scene.walkable)
          if (Math.abs(x-c[0]) <= s[0]/2 && Math.abs(z-c[2]) <= s[2]/2)
            y = Math.max(y,c[1]+s[1]/2);
        return y;
      }
      function clear(x,y,z,moving) {
        const r = player.radius, h = player.height;
        const [w,height,d] = chair.dimensions.map(n => n/2);
        for (const {o,b} of solids) {
          if ((!moving && b.walkable) || (moving && o === chair)) continue;
          const [a,t,c] = b.center.map((n,i) => n + o.position[i]);
          const [sx,sy,sz] = b.size.map(n => n/2);
          if (moving) {
            if (Math.abs(x-a)<sx+w && Math.abs(z-c)<sz+d && Math.abs(y+height-t)<sy+height)
              return false;
          } else {
            const dy = gap(y+h/2,t,sy+h/2-r);
            if (Math.hypot(gap(x,a,sx),dy,gap(z,c,sz)) < r-1e-7) return false;
          }
        }
        return true;
      }
      const feet = scene.spawn.slice();
      function step(dx,dz,moving=false) {
        if (moving && !chair.movable) return;
        const p = moving ? chair.position : feet;
        for (const [axis,delta] of [[0,dx],[2,dz]]) {
          if (!delta) continue;
          const old = p.slice();
          p[axis] += delta;
          p[1] = ground(p[0],p[2]);
          if ((moving && p[1] !== 0) || !isFinite(p[1]) || !clear(...p,moving) || (moving && !clear(...feet,false)))
            p.splice(0,3,...old);
        }
      }
      return {feet,step};
    }
    """#

    static let viewer = #"""
    import * as THREE from 'three';
    import {GLTFLoader} from 'three/addons/loaders/GLTFLoader.js';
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
      lamp.position.set(-1,2.65,-1);
      lamp.castShadow = true;
      lamp.shadow.bias = -0.0003;
      lamp.shadow.mapSize.set(1024,1024);
      const entry = new THREE.PointLight(0xffefdc,6);
      entry.position.set(0,2.5,2.8);
      world.add(model.scene,proxy.scene,lamp,entry,new THREE.HemisphereLight(0xfff9ee,0xb0bbc9,1.35));
      const markers = {door:[0,2.1,1.15],chair:[0.65,1.1,-1.45],desk:[0,0.95,-2.9]};
      const targets = [model.scene];
      for (const id of Object.keys(spots)) {
        const dot = new THREE.Mesh(new THREE.SphereGeometry(0.055),
          new THREE.MeshBasicMaterial({color:0xffc452}));
        dot.position.fromArray(markers[id]);
        dot.userData.id = id;
        world.add(dot);
        targets.push(dot);
      }
      const chair = config.objects.find(o=>o.id==='chair');
      const chairs = [model,proxy].map(g=>g.scene.getObjectByName(chair.id));
      const outline = new THREE.BoxHelper(chairs[0],0xffc452);
      world.add(outline);
      const {feet,step} = studyPhysics(config);
      ui('help').textContent = 'WASD to walk · Drag to look · ' +
        (chair.movable ? 'Click the chair, then use arrows to move it' : 'Click gold hotspots · Fixed furnishings');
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
        selected=chair.movable && id==='chair';
        ui('info').textContent=spots[id] || (selected ? 'Chair selected' : id || '');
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
        if (selected) move('ArrowRight','ArrowLeft','ArrowUp','ArrowDown',dt,true);
        for (const node of chairs) node.position.fromArray(chair.position);
        outline.visible=selected;
        if (selected) outline.update();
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
