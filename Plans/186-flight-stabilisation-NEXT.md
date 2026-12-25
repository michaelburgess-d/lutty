# 186 · Stabilise with flight data

**Deferred, 25 December 2026.** The owner flies with RockSteady on, and none of those clips holds motion data ([measured](dji-avata-2/hardware-log.md)). The warning against stabilising twice moved to [184](184-drone-footage-NEXT.md).

**L.** Turn an unstabilised Avata 2 clip into a smooth one from the camera orientation the drone recorded. This should hold up where picture analysis struggles: fast turns, water, sky and spinning scenery. [Research](dji-avata-2/README.md).

**Condition:** the drone records this data only with stabilisation **off** and the field of view set to **Wide**. Lutty can do nothing extra for other clips.

1. **Read the motion.** Extend the reader from [184](184-drone-footage-NEXT.md) with orientation samples, their time offset from the frame, focal length, four lens coefficients, sensor readout time and direction, and stabilisation mode. DJI stores finished orientations, not raw gyro readings. Follow the timing in telemetry-parser, and check it on clips A, D and E from the [checks](dji-avata-2/camera-checks.md).
2. **Prove it outside the app.** In a script, stabilise clip A and compare it with Gyroflow's result and with RockSteady in clip C. Measure leftover motion against the picture. Stop here if axes, timing or lens cannot be made to agree.
3. **Add a wide-lens warp.** Lutty moves each frame with one flat transform (a homography). That suits the Sony's lenses, but would bend the edges of a 155° picture. Add a warp that turns each output pixel into a direction, rotates it, and looks it up through the lens model. Use one kernel for preview and export. Keep the flat path unchanged for other cameras. Then correct for rolling shutter row by row, since the readout time is known.
4. **Smooth like a drone shot.** Reuse the path smoothing and crop limits in `StabilisationSolver` and `StabilisationCameraMotion`. Keep deliberate turns and banking by default. Offer **Level horizon** as a separate choice only if the recorded orientation proves reliable against gravity. Offer a straightened or a natural wide view, and show the crop.
5. **Connect it.** Give `StabilisationCameraMotion.Source` a second camera instead of a second system. If the drone already stabilised the clip, say so and do not correct it twice. If data is missing, say why and offer picture analysis: "Recorded without motion data. Next time, set EIS off and FOV Wide." Strength, method and level horizon are undoable, recorded by Automation and available in the CLI.

Depends on the solver work and comparison set in [145](145-stabilisation-NEXT.md). Joining recordings the drone split in two is separate. Until it exists, each file is stabilised on its own.

**Done when** the owner prefers the result to the original on real flights and finds it at least close to RockSteady. Check fast rolls, propeller vibration, straight lines at the edges, 4:3, high frame rates, trims, speed changes, and matching preview and export. Sony results must not change.
