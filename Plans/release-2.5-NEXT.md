# v2.5.0 · Lutty 3D

**Approved 27 December 2026.** After [v2.4.0](release-2.4-NEXT.md), turn real objects and spaces into portable, correctly scaled scenes for Three.js and similar engines. Start with an iPhone 18 Pro Max and Sony α7C II. The first scene must work as the base of a game on its own. Gaussian splats are an optional visual layer.

## Release scenarios and milestones

### 25.1 · Put an object on a website · M1

> I photograph a piece of equipment. Visitors can turn it over and inspect the controls.

Guide several overlapping rings of photos. Show blur and missing coverage while another pass is possible. Mask the background, align the views, set scale from depth or a known length, texture and simplify. Export a centred, textured GLB with a useful pivot and a small orbit viewer. Load it independently with standard Three.js GLTFLoader. Inspect the underside, texture seams and a withheld dimension. Explain missing surfaces and unknown scale.

### 25.2 · Walk through my study · M2

> I scan my room with Snap. I can walk through the door, stop at the desk and put a virtual object on it.

Choose [Game Environment](spatial-scenes-NEXT.md#game-environment-capture) in Snap. Capture the furnished room, exposed background, separate props, door positions, reference lengths and lighting. Guide a LiDAR walk with tracking and coverage feedback. Keep the detailed scene and simplified collision mesh aligned. Use RoomPlan where available to name walls, openings and furniture. Let me correct a floor, doorway or label. Walk the [game acceptance route](spatial-scenes-NEXT.md#game-acceptance-route) in the exported viewer without any splat renderer. Verify dimensions independently.

### 25.3 · Add detail with the Sony · M3

> The phone established the shape of the room. I want the books and equipment to look as sharp as my Sony photographs.

Register overlapping Sony photos to the scan. Show matched viewpoints, rejected photos and remaining gaps. Add a missing view without repeating the scan. Compare lettering, edges and texture detail against the phone-only result from withheld viewpoints. Reject a bad match without shifting the floor, scale or interaction points. Keep a photo-only route with a known reference distance.

### 25.4 · See the room as photographed · M4

> I want a more convincing static environment around the playable part of the scene.

Train a local Gaussian representation on the M2 Max and export SPZ alongside GLB. Compare the same camera path in mesh and hybrid modes, including unseen angles, thin edges and a moving foreground object. Offer the enhancement only where it improves the result. Report gaps and cost. A missing SPZ, slow device or failed trainer must leave the full mesh usable.

### 25.5 · Use the scan as a game level · M5

> I want a Three.js project where I can walk around, select furniture and move a chair without rebuilding my room.

Choose **Interactive Game** by default for Game Environment captures. Export the [web package](spatial-scenes-NEXT.md#web-package) and a runnable example. Include a safe spawn, collision geometry, selectable objects, occlusion and a walkable area. Test the same level in an independent glTF viewer and test interaction in Three.js on desktop and phone. Prove a genuinely separate movable prop using a clean background capture. Flag baked-in objects as static.

### 25.6 · Ask an agent to prepare the scene · M6

> Use yesterday’s scan and Sony pictures, exclude people, make the furniture selectable and prepare a mobile version.

Through lutty-cli, inventory measurements, choose frames, run local reconstruction, inspect several views, optimise and validate. Return an editable project, export and report of gaps, uncertain measurements and performance. Check for people in textures and splats. If removal leaves an unseen surface, request another capture or mark the hole. No silent completion, uploads or publishing. Check cancellation, resume, relinking, Undo and Automation replay of edits.

## Three export presets

Use the [same capture and object IDs](spatial-scenes-NEXT.md#export-presets) across presets. Demonstrate all three from the study project in M5, then repeat through lutty-cli in M6.

| Preset | What proves it works |
|---|---|
| Interactive Game | Walk the level with splats disabled, open the door, move the chair and change the game lighting. Repeat with distant splats enabled. |
| Photorealistic Exploration | Follow the same route through a high-detail static room. Activate a hotspot, stop at a wall and check the mesh fallback with the splat file missing. |
| Editable Assets | Import the chair and door individually into a second scene. Check scale, materials, hinge and floor pivots, then switch detail levels without a visible shift. |

## Release trial

Use one tabletop object and one room containing books, a desk, a chair, windows and reflective surfaces. Start with an iPhone LiDAR pass, about 150 overlapping phone images and 100 Sony photographs for the room. Reserve separate photographs and measured lengths for evaluation. Keep private material local.

Compare Apple Object Capture, COLMAP-based reconstruction, MapAnything-assisted geometry, Brush splats and the hybrid result on applicable tasks. Record inputs, failures, operator time, throughput, peak memory, quality from held-out views and device-specific results. Compare geometry only where the output supports it. Include complete help and a tutorial for each workflow.

Initial **targets to validate**, not measured results:

| Check | Target |
|---|---|
| Independent dimensions | Room within 2%, suitable scaled object within 1%. Report worst error and uncertainty. |
| Interactive route | 60 fps on M2 Max, 30 fps on iPhone 18 Pro Max. Report frame-time spikes and loading separately. |
| Delivery | Under 15 MB per object, 50 MB for the room mesh with textures, 10 MB to first interaction through progressive loading. Report optional splats separately. |
| Ordinary object | Under five minutes of hands-on work. Report compute time separately. |

## Boundaries

An inferred single-photo parallax view is an optional experiment, clearly separate from measured scans. Large building interiors and exteriors, DJI aerial fusion, multi-storey registration, generated completion, relighting, dynamic scenes, spatial audio and change tracking follow later. General modelling, game authoring and animation remain outside Lutty.
