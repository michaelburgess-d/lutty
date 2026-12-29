#if os(macOS)
extension SpatialExport {
    static let viewer = """
    <!doctype html>
    <html lang="en">
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <meta name="referrer" content="no-referrer">
    <title>3D model</title>
    <style>
      body { margin:0; background:#202327; color:white; font:15px system-ui }
      canvas { display:block }
      aside { position:fixed; bottom:1rem; left:1rem; right:1rem; display:flex; flex-wrap:wrap;
              align-items:center; gap:1rem; padding:1rem; background:#111d; border-radius:1rem }
      input { vertical-align:middle; accent-color:#94ddcc }
      button { font:inherit; padding:.3rem .8rem; border-radius:.5rem; border:none }
    </style>
    <aside>
      <output>Loading… Serve this folder over HTTP with internet access.</output>
      <label>Light <input id="light" type="range" min="0" max="6" step=".1" value="2"></label>
      <label>Direction <input id="angle" type="range" min="-180" max="180" value="35"></label>
      <button>Reset view</button>
    </aside>
    <script type="importmap">
    {"imports":{"three":"https://cdn.jsdelivr.net/npm/three@0.170.0/build/three.module.js",
                "three/addons/":"https://cdn.jsdelivr.net/npm/three@0.170.0/examples/jsm/"}}
    </script>
    <script type="module">
    const status = document.querySelector('output');
    try {
      const THREE = await import('three');
      const {GLTFLoader} = await import('three/addons/loaders/GLTFLoader.js');
      const {OrbitControls} = await import('three/addons/controls/OrbitControls.js');
      const renderer = new THREE.WebGLRenderer({antialias:true, alpha:true});
      renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
      document.body.append(renderer.domElement);
      const scene = new THREE.Scene();
      const camera = new THREE.PerspectiveCamera(42);
      const controls = new OrbitControls(camera, renderer.domElement);
      const key = new THREE.DirectionalLight();
      scene.add(new THREE.HemisphereLight(0xffffff, 0xdde5ff, 1.6), key);
      const model = await new GLTFLoader().loadAsync('./model.glb');
      scene.add(model.scene);
      const box = new THREE.Box3().setFromObject(model.scene);
      const {center, radius} = box.getBoundingSphere(new THREE.Sphere());
      if (!(radius > 0 && Number.isFinite(radius))) throw Error('Invalid model bounds');
      const width = model.parser.json.asset.extras?.widthMetres;
      status.textContent = (width ? width + ' m wide' : 'Unknown scale') + ' · Drag to orbit, scroll to zoom';
      const draw = () => renderer.render(scene, camera);
      const light = document.querySelector('#light'), angle = document.querySelector('#angle');
      function illuminate() {
        const a = THREE.MathUtils.degToRad(angle.valueAsNumber);
        key.position.set(Math.sin(a), .7, Math.cos(a));
        key.intensity = light.valueAsNumber;
        draw();
      }
      function fit() {
        renderer.setSize(innerWidth, innerHeight);
        camera.aspect = innerWidth / innerHeight;
        const half = THREE.MathUtils.degToRad(camera.fov / 2);
        const distance = 1.15 * radius / Math.sin(Math.min(half, Math.atan(camera.aspect * Math.tan(half))));
        camera.near = radius / 1000;
        camera.far = distance * 20;
        camera.updateProjectionMatrix();
        controls.target.copy(center);
        controls.minDistance = radius * .05;
        controls.maxDistance = distance * 10;
        camera.position.copy(center).add(new THREE.Vector3(0, .25, 1).normalize().multiplyScalar(distance));
        controls.update();
        draw();
      }
      controls.addEventListener('change', draw);
      light.oninput = angle.oninput = illuminate;
      document.querySelector('button').onclick = fit;
      window.addEventListener('resize', fit);
      fit();
      illuminate();
    } catch (error) {
      status.textContent = 'Could not display model. Check HTTP serving, WebGL 2 and internet access. ' + error.message;
    }
    </script>
    </html>
    """
}
#endif
