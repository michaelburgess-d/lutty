# 187 · Goggles 3 live view in Record

**NEXT · M, experimental.** Show the pilot's view as a source in Record, beside a camera and voice, for flying lessons and commentary. [Research](dji-avata-2/README.md).

DJI does not document this route. An independent Mac viewer uses it with Goggles 3, but does not mention the Avata 2, and a firmware update could end it. Build the small test first and keep the feature separate, so that removing it is easy.

**How the viewer does it:** the goggles appear by USB as a DJI network device (`2CA3:0020`). The viewer talks to that device from its own process, without a driver or a change to the Mac's network settings. It opens a session with the goggles at `192.168.60.2`, UDP port 9003, acknowledges packets and receives H.264. There is no sound.

1. **Gate: a small test program** in `Scripts/`. It connects, saves a few seconds of H.264 and prints size, frame rate and gaps. Send only the messages needed to open, acknowledge and close the session. Write it from the MIT-licensed `Multi/` folder, and do not read the current AGPL app. Run [check 4](dji-avata-2/camera-checks.md) with the propellers off. **Stop if the goggles' own picture stutters,** if video does not arrive reliably, or if it needs changes to the goggles.
2. **Add the source.** Put USB and session code in its own module behind a protocol, with a fake that replays generated H.264. Decode with VideoToolbox. Record finds cameras through AVFoundation, so add a second kind of source to its discovery and capture backends, not a pretend webcam. Treat all incoming data as untrusted and limit packet, frame and queue sizes.
3. **Make it dependable.** Mark missing video clearly, never by silently holding an old frame. Reconnect after a pulled cable or lost drone without ending the take. Time frames by arrival, and offer the measured delay as a correction against the voice. Show the goggles' three setup steps only when no video arrives.
4. **Label it honestly:** "For viewers. Fly with the goggles." Setup belongs on the ground, before take-off.

**If the gate fails,** consider receiving the DJI Fly phone app's RTMP stream on the local network. It needs a phone, has a much lower data rate, and would share its receiver with the idea in the [Sony research](sony-a7c2/research/wireless-and-on-camera.md). Plan that separately.

**Later:** replace the live picture with the drone's own 4K recording after landing, aligned by [141](141-edited-sources-and-sync-NEXT.md).

**Done when** a 20-minute take with camera, voice and goggles survives one pulled cable and one drone restart, with every other source complete and in sync. Measure delay, processor load and heat. Repeat the gate after each goggles firmware update.
