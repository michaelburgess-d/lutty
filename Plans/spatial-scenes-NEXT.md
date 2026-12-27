# Spatial capture, reconstruction and web export · v2.5.0

Implementation notes for the [six release scenarios](release-2.5-NEXT.md). Benchmark the candidates before choosing dependencies. Keep the capture data reusable across reconstructors.

## Capture and reconstruction

1. Extend the [v2.4 observation record](release-2.4-NEXT.md#preserve-inputs-for-v250). Snap Scan saves timestamped RGB keyframes, calibrated intrinsics at the recorded resolution, world poses, tracking quality, gravity, available motion, ARKit scene depth in metres with confidence, and mesh anchors. Record coordinate conventions, orientation, depth-to-colour mapping and tracking resets. Test what can run together on the phone. Align a separate RoomPlan pass by shared landmarks if needed. Ordinary Photos imports cannot supply a missing AR session.
2. Keep full-resolution Sony originals. Use available lens calibration and EXIF. For video, evaluate gyro, sensor shift and readout as motion hints. Preserve viewpoint changes. Group brackets at each viewpoint separately. Use consistent colour before looks. Reject blur, moving subjects and poor overlap. Allow printed targets, a scale bar or laser measurements. Reserve independent check distances.
3. Establish a local baseline with [Object Capture](https://developer.apple.com/documentation/realitykit/creating-3d-objects-from-photographs/) and verify material, axis and unit conversion from USDZ to GLB. Compare [COLMAP](https://github.com/colmap/colmap) for registration and bundle adjustment. Fit Sony cameras to shared 2D–3D landmarks, refine with depth confidence and verify reprojection and scale before fusing. Show registration failures. Never imply metric accuracy from unscaled photos.
4. Test [MapAnything](https://github.com/facebookresearch/map-anything) with the Apache checkpoint for initial poses and depth. Compare VGGT and Depth Anything 3 if useful. Use segmentation to propose masks and object IDs. Keep measured, triangulated, predicted and generated content distinguishable. A guessed surface must never silently close a door, supply a measurement or become a collider.
5. Bake a complete UV-textured mesh, simplify into mobile and desktop levels of detail, and build separate geometry for collision and visual occlusion. Preserve sharp corners and openings. Identify baked lighting. Do not promise fully relightable materials. Train [Brush](https://github.com/ArthurBrussee/brush) locally on registered views. Restrict splats to static regions and avoid drawing two appearances of the same surface.
6. Start on the 16 GB Mac for intake and lightweight work, benchmark heavier jobs on the 64 GB M2 Max. Check licences, memory and runtime before distribution. Optional remote GPU work such as gsplat or frontier vision review needs explicit approval for the selected data and cost. Offer local operation. Vision models may suggest labels, coverage gaps and further captures. Validate positions against geometry. Exclude location, serial numbers and private imagery from public metadata by default.

## Game Environment capture

In Snap, choose **Scan → Game Environment**. Show coverage and a resumable checklist. Keep each pass tied to the same room coordinates using stationary landmarks. Keep observations of different door positions and furniture arrangements separate during reconstruction.

1. **Furnished room.** Walk the perimeter and interior. Mark the floor, entrances, player start and objects likely to move. Let local vision suggest interactive objects and missing views. Confirm or correct each suggestion.
2. **Exposed background.** Where practical, scan the cleared room or move one prop at a time. Prompt for specific gaps, such as “Move the chair and photograph the floor and wall behind it.” Check the old shadow as well as the footprint.
3. **Individual props.** Capture each movable object separately from overlapping angles, including its back and contact surfaces. Associate the scan with its original placement and stable ID. Check coverage before putting it back.
4. **Doors.** Capture open and closed positions, the frame, threshold and space behind the door. Record hinge side, pivot and measured clearance. Keep the leaf out of the static wall and splats. Verify its collider follows the leaf and navigation reflects the opening.
5. **Measurements.** Record a known length for scale and reserve independent checks for the doorway, room and prop dimensions. Show any disagreement before export.
6. **Lighting.** Record available ambient estimates, exposure, white balance and optional bracketed reference images. Track baked shadows and highlights so the viewer can explain limits on changing lights.

Allow skipping or resuming a pass. Recheck registration after a tracking reset. If coverage is insufficient, identify the affected object, offer a targeted rescan and keep it static until verified. Test both a complete room and a skipped background pass.

## Export presets

Offer the same presets in the app and lutty-cli. Reuse one reconstruction. Show missing inputs, estimated package size and any fallback before export. Switching presets preserves edits, scale, IDs and source observations.

- **Interactive Game** is the default for Game Environment. Use the interactive web package with optimised textured meshes, independent props, collision and navigation surfaces, object IDs and configurable lights. Keep splats off by default and allow them for distant static scenery. Flag baked illumination when changing lights.
- **Photorealistic Exploration** prioritises high-quality static splats with a complete mesh fallback, invisible collision geometry and named interactive hotspots. Keep captured furnishings fixed. Explain when a scan supports only the mesh tour.
- **Editable Assets** writes a separate named GLB per selected object with metric dimensions, object-local pivots, simplified topology, material and texture maps and multiple levels of detail. Include a manifest mapping IDs to original placements and detail variants. Verify each object loads independently without the scene viewer or splat runtime.

## Web package

- **Portable GLB** is a standalone textured mesh usable with [GLTFLoader](https://threejs.org/docs/pages/GLTFLoader.html). Use metres, right-handed Y-up, a documented local origin, stable node IDs, suitable pivots and tested material colours. Include a simple uncompressed compatibility option. Validate in another engine or viewer.
- **Interactive web scene** adds collision.glb, a separate occlusion proxy where required, scene.json, preview and a runnable Three.js example with pinned dependencies. Document transforms, spawn, walkable regions, object IDs, selection volumes, static or movable status, bounds and asset variants. Use simple primitives or convex colliders for moving props. Keep static collision separate from rendered triangles. Derive navigation from traversable surfaces with player clearance. Include an optional navigation mesh for pathfinding.
- **Photographic enhancement** adds scene.spz and an optional [Spark renderer](https://sparkjs.dev/docs/spark-renderer/). Share the mesh transform. Depth-test against the moving world and use tested depth-only surfaces for opaque scanned occluders where needed. Check alignment for holes or halos. Keep transparent and reflective surfaces under explicit review. Load progressively and fall back to mesh alone.
- **Private reconstruction archive** keeps source references, calibrated poses, measurements, confidence, masks, model versions and rebuild settings. Offer camera JSON, point clouds or COLMAP data for further work. Keep these out of the default public package.

## Game acceptance route

Use a player capsule with documented radius and height. Start clear of geometry, walk through a measured doorway, slide along a wall, stop at a desk and cross a small threshold. Check the floor for snags and the ceiling for clearance. Verify a ray picks the same named item in both modes. Place an object on the desk. Walk a character in front of and behind a wall and check visibility from both sides.

Move a separately captured chair. Its collider, picking and shadow must follow it. Check for a duplicate chair or baked shadow in the old position, including in the splats. Capture an empty room first or rescan the revealed area. If that is impossible, keep the chair static. Repeat with optional assets missing, during streaming and on the mobile preset. Never allow entry into an unloaded collision region. Compare the route and frame times with splats off and on.

Reference implementations: [Three.js octree collision example](https://threejs.org/examples/games_fps.html) and [Rapier character controller](https://rapier.rs/docs/user_guides/javascript/character_controller/).
