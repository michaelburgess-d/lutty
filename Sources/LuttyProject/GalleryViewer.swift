#if os(macOS)
extension GalleryExport {
    static let page = #"""
    <!doctype html>
    <html lang="en">
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <meta name="referrer" content="no-referrer">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; connect-src 'self' blob:; img-src blob: data:">
    <title>3D gallery</title>
    <style>
    body{margin:0;background:#202328;color:#eee;font:15px system-ui;display:flex;height:100dvh}
    main{flex:1;position:relative;min-width:0;min-height:0}
    svg,canvas{position:absolute;inset:0;width:100%;height:100%;pointer-events:none}
    canvas{pointer-events:auto}
    svg{z-index:1;stroke:#ffd56c;stroke-width:3;fill:#202328}
    aside{width:260px;padding:18px;background:#15171b;overflow:auto}
    button,select{font:inherit;padding:.45em .7em;border:0;border-radius:6px;margin:3px 0;background:#363a41;color:white;cursor:pointer;overflow-wrap:anywhere}
    button:hover,button[aria-current=true]{background:#21675e}
    h1{font-size:20px;margin:0 0 10px}
    output{display:block;margin:14px 0;overflow-wrap:anywhere;color:#ffd56c}
    small{display:block;color:#b6bbc5;margin:10px 0}
    #list button{display:block;width:100%;text-align:left}
    @media(max-width:670px){body{flex-direction:column}aside{width:auto;max-height:38dvh}}
    </style>
    <main><svg aria-hidden="true"></svg></main>
    <aside>
      <h1>3D gallery</h1>
      <select aria-label="Model"></select> <button id="fit">Fit</button>
      <small>Drag to orbit · Scroll to zoom · Shift-drag to pan</small>
      <button id="view">Save view</button> <button id="note">Annotate</button> <button id="measure">Measure</button>
      <output>Loading gallery…</output>
      <button id="play">Play tour</button> <button id="save">Download guide</button>
      <small>Stops play in order. Download your guide before closing to keep changes.</small>
      <div id="list"></div>
      <button id="remove">Remove selected stop</button>
    </aside>
    <script src="three.js"></script><script src="gallery.js"></script>
    </html>
    """#

    static let script = #"""
    const $ = selector => document.querySelector(selector);
    const statusText = $('output');
    async function gallery() {
      const guide = await (await fetch('gallery.json')).json();
      const main = $('main'), menu = $('select'), svg = $('svg');
      guide.fingerprints.forEach((_, i) => menu.add(new Option('Model ' + (i+1), i)));
      const renderer = new THREE.WebGLRenderer({antialias:true, alpha:true});
      renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
      const canvas = renderer.domElement;
      main.append(canvas);
      const scene = new THREE.Scene(), camera = new THREE.PerspectiveCamera(42);
      const controls = new THREE.OrbitControls(camera, canvas);
      const sun = new THREE.DirectionalLight(0xffffff, 2);
      sun.position.set(1,2,3);
      scene.add(sun, new THREE.HemisphereLight(0xffffff,0xdde5ff,1.6));
      let current = -1, model, bounds, unit, generation = 0, active = -1, timer, playing = false;
      let points = [], needed = 0, down;
      function draw() {
        renderer.render(scene, camera);
        svg.replaceChildren();
        const coords = points.map(p => {
          const v = new THREE.Vector3().fromArray(p).project(camera);
          return [(1+v.x)*main.clientWidth/2,(1-v.y)*main.clientHeight/2,v.z];
        });
        if (coords.some(p => Math.abs(p[2]) > 1)) return;
        function shape(name, attrs) {
          const el = document.createElementNS(svg.namespaceURI, name);
          for (const key in attrs) el.setAttribute(key, attrs[key]);
          svg.append(el);
        }
        if (coords.length === 2) shape('line',{x1:coords[0][0],y1:coords[0][1],x2:coords[1][0],y2:coords[1][1]});
        coords.forEach(([cx,cy]) => shape('circle',{cx,cy,r:5}));
      }
      function resize() {
        const w = main.clientWidth, h = main.clientHeight;
        if (!w || !h) return;
        renderer.setSize(w,h,false);
        camera.aspect = w/h;
        camera.updateProjectionMatrix();
        draw();
      }
      new ResizeObserver(resize).observe(main);
      resize();
      controls.addEventListener('change', draw);
      function pause() {
        playing = false;
        clearTimeout(timer);
        $('#play').textContent = 'Play tour';
      }
      controls.addEventListener('start', pause);
      function dispose(root) {
        root.traverse(n => {
          n.geometry?.dispose();
          for (const m of [].concat(n.material || [])) {
            for (const v of Object.values(m)) if (v?.isTexture) v.dispose();
            m.dispose();
          }
        });
      }
      function list() {
        $('#list').replaceChildren();
        guide.stops.forEach((stop,i) => {
          const button = document.createElement('button');
          button.textContent = (i+1) + ' · ' + stop.label;
          button.setAttribute('aria-current', String(i === active));
          button.onclick = () => { pause(); show(stop.model,i); };
          $('#list').append(button);
        });
        $('#remove').disabled = active < 0;
        $('#play').disabled = !guide.stops.length;
      }
      async function show(index, selected = -1) {
        const token = ++generation;
        needed = 0; points = []; active = -1;
        menu.value = index;
        list();
        try {
          if (index !== current) {
            if (model) { scene.remove(model); dispose(model); model = null; current = -1; }
            draw();
            statusText.textContent = 'Loading model…';
            const gltf = await new THREE.GLTFLoader().loadAsync('model-' + (index+1) + '.glb');
            if (generation !== token) { dispose(gltf.scene); return; }
            bounds = new THREE.Box3().setFromObject(gltf.scene).getBoundingSphere(new THREE.Sphere());
            if (!(bounds.radius > 0 && Number.isFinite(bounds.radius))) throw Error('Invalid model bounds');
            unit = gltf.parser.json.asset.extras?.units === 'metres' ? ' m' : ' model units';
            model = gltf.scene;
            current = index;
            scene.add(model);
          }
          const {radius,center} = bounds;
          const half = Math.min(1,camera.aspect)*Math.tan(camera.fov*Math.PI/360);
          const distance = 1.1*radius/Math.sin(Math.atan(half));
          camera.near = radius/1000; camera.far = Math.max(1000*radius,distance*10);
          camera.updateProjectionMatrix();
          active = selected;
          const stop = guide.stops[active];
          if (stop) {
            points = stop.points;
            camera.position.fromArray(stop.eye);
            controls.target.fromArray(stop.target);
            statusText.textContent = stop.label;
          } else {
            camera.position.copy(center).add(new THREE.Vector3(0,0,distance));
            controls.target.copy(center);
            statusText.textContent = unit === ' m' ? 'Scale in metres' : 'Physical scale unknown';
          }
          controls.update(); draw(); list();
          if (playing) {
            if (active+1 < guide.stops.length) timer = setTimeout(() => show(guide.stops[active+1].model,active+1),4500);
            else pause();
          }
        } catch (error) {
          if (generation === token) { pause(); statusText.textContent = 'Cannot load model. ' + error.message; }
        }
      }
      function record(label) {
        needed = 0;
        if (!label?.trim()) { points = []; draw(); statusText.textContent = 'Cancelled'; return; }
        guide.stops.push({model:current, label:label.trim().slice(0,500), points,
                          eye:camera.position.toArray(), target:controls.target.toArray()});
        show(current, guide.stops.length-1);
      }
      function begin(count) {
        if (!model) return;
        pause(); active = -1; points = []; needed = count; draw(); list();
        if (!count) record(prompt('View name'));
        else statusText.textContent = 'Click a point on the model';
      }
      canvas.onpointerdown = e => { down = [e.clientX,e.clientY]; };
      canvas.onclick = e => {
        if (!needed || !model || !down || Math.hypot(e.clientX-down[0],e.clientY-down[1]) > 4) return;
        const ray = new THREE.Raycaster(), rect = canvas.getBoundingClientRect();
        ray.setFromCamera({x:2*(e.clientX-rect.left)/rect.width-1,y:1-2*(e.clientY-rect.top)/rect.height},camera);
        const hit = ray.intersectObject(model,true)[0];
        if (!hit) return;
        points.push(hit.point.toArray()); draw();
        if (points.length < needed) statusText.textContent = 'Click the second point';
        else if (needed === 1) record(prompt('Annotation'));
        else record(Number(hit.point.distanceTo(new THREE.Vector3().fromArray(points[0])).toPrecision(5)) + unit);
      };
      menu.onchange = $('#fit').onclick = () => { pause(); show(Number(menu.value)); };
      $('#view').onclick = () => begin(0);
      $('#note').onclick = () => begin(1);
      $('#measure').onclick = () => begin(2);
      $('#remove').onclick = () => { pause(); guide.stops.splice(active,1); show(current); };
      $('#play').onclick = () => {
        if (playing) return pause();
        playing = true; $('#play').textContent = 'Stop tour'; show(guide.stops[0].model,0);
      };
      $('#save').onclick = () => {
        const link = document.createElement('a');
        link.href = URL.createObjectURL(new Blob([JSON.stringify(guide,null,2)],{type:'application/json'}));
        link.download = 'guide.json'; link.click();
        setTimeout(() => URL.revokeObjectURL(link.href),1000);
      };
      await show(0);
    }
    gallery().catch(error => { statusText.textContent = 'Use Lutty preview with WebGL 2. ' + error.message; });
    """#
}
#endif
