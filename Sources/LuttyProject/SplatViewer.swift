#if os(macOS)
import Foundation

extension SplatExperiment {
    static func viewer(_ cloud: Data) -> String {
        #"""
        <!doctype html><html lang="en"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self' blob:; img-src blob: data:">
        <title>Mesh and Gaussian splats</title>
        <style>
        body{margin:0;background:#192128;color:white;font:15px system-ui}canvas{display:block}
        aside{position:fixed;bottom:1rem;left:1rem;right:1rem;background:#10151ceb;padding:1rem;border-radius:12px}
        button{font:inherit;padding:.4rem .8rem;margin-right:.6rem}output{display:block;margin-top:.6rem}
        </style>
        <aside><button disabled>Show hybrid</button>Drag to orbit · Scroll to zoom · Double-click a mesh to focus
        <output>Loading mesh…</output></aside>
        <script src="three.js"></script>
        <script id="splats" type="application/octet-stream">\#(cloud.base64EncodedString())</script>
        <script type="module">
        const info=document.querySelector('output'), toggle=document.querySelector('button');
        try {
          const renderer=new THREE.WebGLRenderer({alpha:true,antialias:true});
          const canvas=renderer.domElement, gl=renderer.getContext();
          document.body.append(canvas);
          const scene=new THREE.Scene(), camera=new THREE.PerspectiveCamera(42);
          const controls=new THREE.OrbitControls(camera,canvas);
          const model=(await new THREE.GLTFLoader().loadAsync('./model.glb')).scene;
          const key=new THREE.DirectionalLight(0xffffff,2);
          key.position.set(1,2,3);
          scene.add(model,key,new THREE.HemisphereLight(0xffffff,0xcdddee,1.6));
          const {center,radius}=new THREE.Box3().setFromObject(model).getBoundingSphere(new THREE.Sphere());
          if(!(radius>0 && isFinite(radius))) throw Error('Invalid mesh bounds');
          controls.target.copy(center);
          camera.position.copy(center).add(new THREE.Vector3(0,0,radius*3.3));
          camera.near=radius/1000; camera.far=radius*100;
          controls.update();
          let overlay, hybrid=false, detail='Mesh only', times=['—','—'];
          function draw(){
            const start=performance.now();
            renderer.render(scene,camera);
            if(hybrid){
              try { overlay(); }
              catch { hybrid=false; toggle.disabled=true; detail='Mesh only · Splat rendering failed'; }
              finally { renderer.resetState(); }
            }
            times[+hybrid]=(performance.now()-start).toFixed(2);
            info.textContent=detail+' · Last CPU draw (ms) · Mesh '+times[0]+' / Hybrid '+times[1];
          }
          function resize(){
            renderer.setSize(innerWidth,innerHeight);
            camera.aspect=innerWidth/innerHeight;
            camera.updateProjectionMatrix();
            draw();
          }
          resize();
          addEventListener('resize',resize);
          controls.addEventListener('change',draw);
          canvas.ondblclick=e=>{
            const ray=new THREE.Raycaster();
            ray.setFromCamera({x:e.clientX/innerWidth*2-1,y:1-e.clientY/innerHeight*2},camera);
            const hit=ray.intersectObject(model,true)[0];
            if(hit){ controls.target.copy(hit.point); controls.update(); }
          };
          const payload=document.getElementById('splats')?.textContent;
          if(payload){
            try {
              const bytes=Uint8Array.from(atob(payload),c=>c.charCodeAt(0));
              if(bytes.length!==\#(cloud.count)) throw Error();
              overlay=makeOverlay(gl,camera,bytes);
              detail=(bytes.length/32).toLocaleString()+' splats · '+(bytes.length/32*104/1e6).toFixed(2)+' MB estimated buffers';
              toggle.disabled=false;
              toggle.onclick=()=>{
                hybrid=!hybrid;
                toggle.textContent=hybrid?'Show mesh':'Show hybrid';
                draw();
              };
            } catch { detail='Mesh only · Cannot load splats'; }
          }
          draw();
        } catch(error){ info.textContent='Cannot open mesh · '+error.message; }

        // Use the mesh depth buffer. The Gaussian pass never writes depth or joins the picking scene.
        function makeOverlay(g,camera,bytes){
          const program=g.createProgram();
          function shader(type,source){
            const s=g.createShader(type);
            g.shaderSource(s,source); g.compileShader(s);
            if(!g.getShaderParameter(s,g.COMPILE_STATUS)) throw Error(g.getShaderInfoLog(s));
            g.attachShader(program,s);
          }
          shader(g.VERTEX_SHADER,`#version 300 es
          layout(location=0) in vec3 point;
          layout(location=1) in vec3 sigma;
          layout(location=2) in vec4 rgba;
          layout(location=3) in vec4 rotation;
          uniform mat4 view,projection;
          out vec2 uv;
          out vec4 color;
          vec3 rotateAxis(vec4 q,vec3 v){
            return v+2.0*cross(q.yzw,cross(q.yzw,v)+q.x*v);
          }
          void main(){
            vec4 p=view*vec4(point,1.);
            gl_Position=projection*p;
            if(p.z>=0.) return;
            vec4 q=normalize(rotation-128.);
            mat3 axes=mat3(view)*mat3(rotateAxis(q,vec3(sigma.x,0,0)),
              rotateAxis(q,vec3(0,sigma.y,0)),rotateAxis(q,vec3(0,0,sigma.z)));
            // Perspective Jacobian times rotated scales, then Cholesky of projected covariance.
            vec3 x=vec3(1,0,-p.x/p.z)*axes*projection[0][0];
            vec3 y=vec3(0,1,-p.y/p.z)*axes*projection[1][1];
            float a=max(length(x),1e-12), b=dot(x,y)/a, c=sqrt(max(0.,dot(y,y)-b*b));
            uv=vec2((gl_VertexID&1)*2-1,(gl_VertexID>>1)*2-1)*3.;
            gl_Position.xy+=mat2(a,b,0.,c)*uv;
            color=rgba;
          }`);
          shader(g.FRAGMENT_SHADER,`#version 300 es
          precision highp float;
          in vec2 uv;
          in vec4 color;
          out vec4 pixel;
          void main(){
            float d=dot(uv,uv);
            if(d>9.) discard;
            pixel=vec4(color.rgb,color.a*exp(-.5*d));
          }`);
          g.linkProgram(program);
          if(!g.getProgramParameter(program,g.LINK_STATUS)) throw Error(g.getProgramInfoLog(program));
          const vao=g.createVertexArray(), buffer=g.createBuffer();
          g.bindVertexArray(vao); g.bindBuffer(g.ARRAY_BUFFER,buffer);
          for(const [i,n,type,norm,offset] of [[0,3,g.FLOAT,false,0],[1,3,g.FLOAT,false,12],
            [2,4,g.UNSIGNED_BYTE,true,24],[3,4,g.UNSIGNED_BYTE,false,28]]){
            g.enableVertexAttribArray(i); g.vertexAttribPointer(i,n,type,norm,32,offset); g.vertexAttribDivisor(i,1);
          }
          g.bindVertexArray(null);
          const count=bytes.length/32, floats=new Float32Array(bytes.buffer), sorted=new Uint8Array(bytes.length);
          const depth=new Float32Array(count), order=Uint32Array.from({length:count},(_,i)=>i);
          return ()=>{
            const m=camera.matrixWorldInverse.elements;
            for(let i=0;i<count;i++) depth[i]=m[2]*floats[i*8]+m[6]*floats[i*8+1]+m[10]*floats[i*8+2];
            order.sort((a,b)=>depth[a]-depth[b]);
            for(let i=0;i<count;i++) sorted.set(bytes.subarray(order[i]*32,order[i]*32+32),i*32);
            g.useProgram(program); g.bindVertexArray(vao); g.bindBuffer(g.ARRAY_BUFFER,buffer);
            g.bufferData(g.ARRAY_BUFFER,sorted,g.DYNAMIC_DRAW);
            g.uniformMatrix4fv(g.getUniformLocation(program,'view'),false,m);
            g.uniformMatrix4fv(g.getUniformLocation(program,'projection'),false,camera.projectionMatrix.elements);
            g.enable(g.DEPTH_TEST); g.depthMask(false); g.disable(g.CULL_FACE);
            g.enable(g.BLEND); g.blendFuncSeparate(g.SRC_ALPHA,g.ONE_MINUS_SRC_ALPHA,g.ONE,g.ONE_MINUS_SRC_ALPHA);
            g.drawArraysInstanced(g.TRIANGLE_STRIP,0,4,count);
            g.bindVertexArray(null);
          };
        }
        </script></html>
        """#
    }
}
#endif
