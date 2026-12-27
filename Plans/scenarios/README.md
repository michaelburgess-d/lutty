# Core scenarios

**Status:** Requested by the owner on 25 December 2026. Targets are proposals. Only the figures marked *measured* have been measured. All ten were investigated the same day and **none passes in full yet**: see [what to fix first](investigation.md).

These are the jobs Lutty has to do extremely well for its owner. They refine its core capabilities. **They don't exclude anything:** other features stay, and can still be added. Use them to plan, audit and review the core work. [UX-CRITERIA.md](../../Docs/UX-CRITERIA.md) covers how any screen must behave. This file covers which whole jobs matter, and how fast they must be.

Use S1–S10 for continuing workflows. The [release roadmaps](../roadmaps/README.md) define separate checks for [v2.4.0 photography, sharing and teaching (24.1–24.12)](../roadmaps/v2.4.0.md) and [v2.5.0 spatial capture and export (25.1–25.6)](../roadmaps/v2.5.0.md#release-scenarios-and-milestones).

## The owner

| | |
|---|---|
| **Shoots with** | iPhone 18 Pro Max and Sony A7C II. DJI Avata 2 now and then, perhaps more later |
| **Shares to** | WhatsApp within moments. Instagram later, often the same material |
| **Edits** | Photos: look and crop. Video: trim, look, and joining key moments from several recordings |
| **Teaches** | About two days a week, remotely, on Zoom, Teams and similar. Software engineering, data science |
| **Writes courseware** | Often with ts-builder (`~/repo/ts-builder`), which plays finished videos and does not record or edit them |
| **Works with AI agents** | Extensively. Wants them to do more of this unasked, or from a one-line request |

## The scenarios

| | Scenario | How often | What decides it |
|---|---|---|---|
| [S1](#s1--snap-and-send) | Snap and send | Most days | Seconds from shutter to WhatsApp |
| [S2](#s2--trim-and-send) | Trim and send | Most days | Seconds from opening a clip to WhatsApp |
| [S3](#s3--now-the-instagram-version) | Now the Instagram version | Weekly | Nothing is done twice |
| [S4](#s4--a-day-out-becomes-a-post) | A day out becomes a post | Weekly | Minutes of choosing |
| [S5](#s5--key-moments-become-one-video) | Key moments become one video | Weekly | Minutes of hunting through footage |
| [S6](#s6--teach-live) | Teach live | Twice a week | Nothing goes wrong, and code is readable |
| [S7](#s7--after-class) | After class | Twice a week | Minutes of work for each hour taught |
| [S8](#s8--a-clip-for-the-course) | A clip for the course | Weekly, in bursts | From idea to a passing course check, and cheap to redo |
| [S9](#s9--a-flight-becomes-a-clip) | A flight becomes a clip | Occasionally | Needs no remembering |
| [S10](#s10--the-draft-is-waiting) | The draft is waiting | Every day, in the background | Drafts accepted without changes |

When two scenarios conflict, S1, S2 and S6 win. The first two happen most. S6 is the only one that fails in front of other people.

How often each happens is inferred from the owner's description, and needs correcting.

## Rules for all of them

1. **Send first, improve later.** The first share never waits for a project, a name, an analysis or a download.
2. **Start where the file is.** A cable, a card, AirDrop, Apple Photos, a folder or a finished meeting recording. Finding the file is part of the job, and counts.
3. **Last time's choices are already on.** Look, destination and layout are remembered for each kind of job.
4. **One edit, many versions.** WhatsApp, Instagram and course versions come from the same edit.
5. **The clock runs from start to sent.** It includes import, waiting and checking the result, not only time inside Lutty.
6. **The simplest rival counts.** If the iPhone's own share button is quicker and the result is as good, the scenario fails.
7. **Shared files hold no location or serial number** unless asked.

### What agents may do

| Level | Meaning |
|---|---|
| **Prepare** | Works unasked: imports, sorts, drafts. Everything it makes is a draft, and can be undone |
| **On request** | One sentence starts it, and it comes back with a finished draft to approve |
| **Never** | Sends or posts, deletes an original or empties a card, puts learners' faces, names or voices in anything public, or uploads class recordings to an outside service without being asked |

An agent uses the same edits as the app. The owner can open its draft, see what was decided and why, change one thing and keep the rest.

---

## S1 · Snap and send

> I've just taken a photo. I want it in a WhatsApp chat, looking good, before the moment has passed.

**Starts** when the shutter closes. **Ends** with the styled photo in the chat, ready to send.

| Variant | Target |
|---|---|
| **a. iPhone photo, away from the Mac** | ≤ 2 taps more than sharing the original from Photos, ≤ 10 s |
| **b. Sony photo, away from the Mac** | ≤ 4 actions, ≤ 15 s |
| **c. Either, at the Mac** | ≤ 3 steps once the photo is there, ≤ 5 s |

**Must be true**
- The last look and Auto are already on. The photo keeps its original shape, with a crop one step away. Changing the look is one swipe or click.
- The newest photo is offered first. Five-star ones are one step away.
- The phone stays on its own network, and the camera's Wi-Fi is never joined.

**Agents:** none in the way. In the background, they file the original for S3 and S4.

**Today:** c works for the Sony: `⌘C` on the Camera page, or `lutty-cli camera latest --target whatsapp` with a folder. On a hotspot the camera reached a Mac in about 2 seconds (*measured*). iPhone photos come through the system Photos picker or as files, in 7 to 9 steps. a and b have nothing, because Lutty Snap is only planned.

**Biggest gap:** the phone. [Lutty Snap](../sony-a7c2/iphone-app.md) will handle iPhone photos and clips as well as the Sony's (owner, 25 December 2026). The iPhone part comes first, because it does not depend on the untested step: whether the camera can send to the phone.

## S2 · Trim and send

> This clip is good for about eight seconds in the middle. Cut it, make it look nice, send it.

**Starts** with one clip on the Mac. **Ends** with the file on the clipboard, sized for WhatsApp. WhatsApp isn't in the Mac's Share menu.

**Target:** ≤ 5 steps and ≤ 20 s of work: open, start, end, copy, paste. A 15-second 4K clip is ready ≤ 5 s after the last edit.

**Must be true**
- The clip plays at once, including 4K HDR from the iPhone and S-Log3 from the Sony.
- Trimming needs no project, timeline knowledge or mode.
- HDR and log clips look right on the receiving phone. Sideways clips are upright.
- The file fits WhatsApp's limit without a decision. If quality has to drop noticeably, Lutty says so.

**Agents, on request:** "send me the bit where she blows out the candles" returns a trimmed clip to approve.

**Today:** 7 steps for the first clip, 9 with a look, and 5 for the next one. 15 seconds of 4K HDR exports in 5.4 s (*measured*). A 60-second 1080p export takes about 9.6 s, limited by the media engine (*measured*).

**Biggest gap:** getting the clip into WhatsApp, then its quality. On the phone there is no route until [Lutty Snap](../sony-a7c2/iphone-app.md), which will handle clips too.

## S3 · Now the Instagram version

> I sent that to the family on Saturday. On Tuesday I want it on Instagram, done a bit more carefully.

**Starts** with something already shared in S1 or S2. **Ends** with an Instagram file, cover and caption, on the phone or ready to post.

**Target:** ≤ 6 steps, and no earlier choice made again.

**Must be true**
- Recently shared items are easy to find, with their trim and look intact.
- Changing shape to 4:5 or 9:16 keeps the subject in frame. The WhatsApp version stays as it was.
- The export starts from the original, never from the compressed WhatsApp copy.
- The finished post reaches the iPhone without the owner looking for it.

**Agents, prepare:** once something has been shared, draft its Instagram crop, cover and two captions in the owner's style.

**Today:** Instagram presets, safe zones, covers, Post Notes, caption copying and Save to Photos exist. Virtual copies are being built on `stream/protect`.

**Biggest gap:** no "recently shared" list leads back to the edit. Shares from the Camera page and from the phone leave no edit at all.

## S4 · A day out becomes a post

> I have 200 photos and a few clips from the phone and the Sony. I want the best eight, matching, as a carousel, and maybe a Reel.

**Starts** when the card or folder is connected. **Ends** with a carousel, and a Reel if wanted, in Instagram's sizes.

**Target:** ≤ 5 minutes of work for 200 mixed files. First picture ≤ 1 s. Never waiting for analysis.

**Must be true**
- iPhone and Sony files sit in one set, in the order they were taken, even if one clock is wrong.
- Bursts and near-duplicates are one decision. Camera stars count.
- The two cameras look as if they belong together, with natural skin.
- The order, cover and crops are suggested, and quick to change.

**Agents, prepare:** choose 8 to 12, match them, crop them, order them and write a caption. **On request:** "fewer of the food, more of the kids".

**Today:** strong. Cull and Style & Send do most of this. 42 starred photos went from card to Style & Send in 2.5 s once chosen, and exported at 2048 px in 20 s (*measured* with a pretend card). Choosing takes about 145 decisions for 204 files.

**Biggest gap:** order and choosing. Two cameras come out in file-name order, and nothing suggests the best ten. Then the iPhone half. Lutty does not recognise a connected iPhone, and Apple Photos can be reached only by hand through the picker, so an agent cannot fetch from it. Matching between iPhone and Sony has not been checked on real files.

## S5 · Key moments become one video

> There are a dozen recordings from the trip. I want one minute with the good bits.

**Starts** with 5 to 20 recordings, up to an hour in total. **Ends** with one 30 to 90 second video, vertical or landscape.

**Target:** a watchable first cut ≤ 2 minutes after choosing the files. ≤ 5 minutes of work to a finished video.

**Must be true**
- The first cut is made of real moments, with whole sentences and actions, not evenly spaced slices.
- Any shot can be swapped, trimmed or pinned in one or two steps. Rebuilding keeps what is pinned.
- Photos, iPhone, Sony and drone clips mix, with even colour and sound.
- A shot's own edits carry into the video, including speed changes.

**Agents, prepare:** find the moments and draft the cut. **On request:** "a bit faster, end on the sunset, no music".

**Today:** Moments, highlights, beat sync and Reel styles exist. "Edit for Me" ([146](../146-intelligent-reels-NEXT.md)) is being written on `stream/shoot`.

**Biggest gap:** the Reel ignores Moments. In testing, Moments found the right part and the Reel used another. Neither has been judged on the owner's footage. On `main`, clips with speed changes cannot join a Reel; a fix is in progress.

## S6 · Teach live

> Class starts in two minutes. I need my screen, my camera and my notes working, and people at the back must be able to read the code.

**Starts** when the owner sits down. **Ends** when the call ends, with a recording saved if one was wanted.

**Target:** ≤ 2 actions and ≤ 15 s from opening Lutty to on air with the last setup. No interruptions in a 3-hour session. 14-point code readable in a 720p view of the call, in the Screen layout. Beside a camera it needs about 18-point (*measured*).

**Must be true**
- The setup is remembered: camera, microphone, screen, layout, meeting app.
- A missing microphone or a refused permission is shown before the class starts, with the fix.
- Notes, notifications and other windows never reach learners.
- Zooming, highlighting, switching view and marking a moment each take one key, without leaving the editor or terminal.
- If Lutty fails, the class continues. Falling back to the meeting app's own sharing takes one step.
- The Mac stays cool and quiet enough to run demos beside the call.

**Agents, prepare:** before class, check devices, disk space and layout, and say only what is wrong. **Never** change anything on air.

**Today:** Record and Stream are built, with layouts, global keys, marks and "Record too". Nobody has checked Stream in Zoom or Teams from a second machine. Larger cursor and clicks ([119](../119-live-legibility-and-show-keys-NEXT.md)) are being written on `stream/recording`.

**Biggest gap:** trust. The 30-minute clock check, sleep and lid behaviour, interrupted recordings and the real meeting apps are all [untested](../../Docs/OPEN_ISSUES.md). Until they pass, this scenario should not be relied on. Lutty also doesn't notice when the picture learners see has stopped.

## S7 · After class

> The session ran two hours. Learners who missed it want the useful part, and two explanations deserve to be clips.

The owner records classes and reuses them.

**Starts** with a Lutty take, or a recording downloaded from Zoom or Teams. **Ends** with a catch-up video with chapters and captions, and up to five short clips.

**Target:** ≤ 10 minutes of work for each hour taught. A playable draft ≤ 1 minute after opening.

**Must be true**
- Breaks, waiting and "can you see my screen?" are proposed as cuts, never cut silently.
- Learners' faces, names and chat are covered by default, and questions can be left out.
- Speech is clear and level. Code stays sharp.
- Chapters come from marks made in class, then from topics.
- Captions spell technical terms correctly: library names, commands, identifiers.
- Everything is processed on this Mac.

**Agents, prepare:** cut list, chapters, captions, summary and suggested clips, each with a time and a reason. **On request:** "make the part about joins a 90-second clip".

**Today:** a meeting recording can be split into regions, tidied, and have other people blurred, but **the blurring is unreliable, so don't share the result yet**. Transcript editing, dialogue levelling and lesson-to-clips are on unmerged branches.

**Biggest gap:** privacy, then cuts, then words. Learners can be shown with Hide Others on. Cutting out a break can leave the picture black. `main` cannot transcribe, so it has no captions or topics.

## S8 · A clip for the course

> This lesson needs a 90-second demo. I want to record it, clean it up and have it in the course, and redo one step when the software changes.

**Starts** inside a ts-builder course, at the lesson that needs it. **Ends** when `./builder check` passes with the clip in the lesson.

**Target:** ≤ 10 minutes of work for a 2-minute clip, including the recording. Replacing one step later ≤ 5 minutes.

**Must be true**
- One export writes all that ts-builder requires (`./builder docs`, "Add a video with captions"): video, WebVTT captions, Markdown transcript, poster picture, and the `media.toml` entry (`id`, `kind`, `title`, `minutes` and file names).
- Fluffed sentences and long pauses go quickly. Typing and waiting can be sped up without touching speech.
- Course clips share one style: size, title card, fonts, sound level.
- A re-export keeps the same `id` and file names, so lessons don't change.
- The project behind each clip can be found again from the course a year later.
- Stills work the same way: a clean, cropped screenshot with alt text.

**Agents, on request:** from a lesson file, write the script, set up the recording, then edit, caption, export and run the check. The owner only speaks. **Prepare:** when a product changes, list the clips that now show the old version.

**Not Lutty's job:** ts-builder already generates scripted animations, terminal and browser recordings, and synthetic narration. Lutty handles a person demonstrating something real.

**Today:** recording, layouts, speed changes and frame export exist. A cut works on one file, not on a whole take. Nothing in Lutty knows about ts-builder.

**Biggest gap:** cutting a whole take in step, then captions, transcript and a "course clip" export. ts-builder only warns about a missing transcript. Replacing a passage ([167](../167-replace-a-passage-NEXT.md)) is being written.

## S9 · A flight becomes a clip

> I flew this morning. I want the best 20 seconds, smooth and with proper colour.

**Starts** when the drone or its card is connected. **Ends** as S2 or S5 does.

**Target:** ≤ 6 steps. It must work after months without flying, with nothing to look up.

**Must be true**
- Lutty recognises the drone and shows its flights.
- A clip the drone already steadied isn't steadied again, and long flights are reduced to a few candidates.
- Shared files leave out the flight path, home position and serial number. Lutty never shows the serial number.

**Agents, prepare:** copy, check and draft three candidate clips.

**Today:** 10 or 11 steps, and one and a half to two minutes for a flight of over four minutes (*measured* on the owner's clips). Colour is right, because they are in Standard. Exports hold no location or serial number. Lutty recognises only Sony cards.

**Biggest gap:** recognition ([184](../184-drone-footage-NEXT.md)), then Copy for WhatsApp. Colour and stabilising from flight data are deferred: the owner's clips need neither. Keep this small until the owner flies more.

## S10 · The draft is waiting

> I plugged the camera in and went to make tea. When I came back, a post, a clip and yesterday's class were ready to look at.

**Starts** when new material arrives: a card, an AirDrop, new iPhone photos, a finished recording. **Ends** when the owner approves, changes or discards each draft.

**Target:** ≥ 7 in 10 drafts approved with at most one change. ≤ 1 minute to deal with a draft. No missed or doubled files.

**Must be true**
- One place lists what is ready, newest first, each playable at once.
- It recognises the job: a burst of family photos is S4, a two-hour screen recording is S7.
- Corrections are remembered. Changing the same thing three times changes the default.
- It works while Lutty is open, never takes over the screen, and pauses during S6.
- An agent can do each step with `lutty-cli`, find the commands itself, and see a picture of the result before saying it is finished.
- A failure says what is missing. It never delivers something plausible but wrong.

**Today:** the command line covers most edits, with JSON results, dry runs and saved workflows. Folder watching adds and analyses new files, but only in the folder that is open in the app.

**Biggest gaps,** in order
1. Drafts have nowhere to wait.
2. Some wrong results look right, such as a failed export reported as a success.
3. Nothing starts work when material arrives.
4. Agents cannot reach Apple Photos through Lutty.
5. Commands that change or export a project are refused while it is open. An agent can work on a copy.

---

## Tutorials and help

These are core features, so each scenario gets a tutorial of its own and full help. Lutty has 30 guides today, nearly all about one tool. The closest to a whole job are Edit a Video, Cull a Shoot and Make a Reel. None covers the Camera page, sending from Style & Send, recording, streaming, Composite or working with an agent.

| Scenario | Tutorial | Covers | Builds on |
|---|---|---|---|
| S1 | **Snap & Send** | Newest photo, look, crop, WhatsApp. Separate short versions for iPhone and Sony, including the one-time hotspot setup | None |
| S2 | **Trim & Send a Clip** | Open, trim both ends, look, size, share | Edit a Video |
| S3 | **Turn a Share into a Post** | Find it again, new shape, cover, caption, onto the phone | Export Several Formats at Once |
| S4 | **From a Day Out to a Post** | Bring in both cameras, choose, match, order, carousel, Reel | Cull a Shoot, Match Two Shots |
| S5 | **One Video from Many Clips** | Find moments, first cut, swap, pin, finish | Make a Reel, Keep the Best Moment |
| S6 | **Teach on Zoom or Teams** | Setup, a rehearsal off air, going live, the live keys, what to do when something fails | None |
| S7 | **From Class to Catch-Up Video** | Open a take or a meeting recording, hide learners, review cuts, chapters, captions, clips | None |
| S8 | **Make a Course Clip** | Record, tidy, captions, export into ts-builder, replace one step later | None |
| S9 | **Fly, Pick, Share** | Settings to choose before flying, connect, pick, colour, steady | Stabilise Handheld Video |
| S10 | **Let an Agent Prepare It** | What agents may do, a first request, approving and correcting drafts | Record a Workflow |

**A scenario's help is complete when**
- The tutorial goes from the scenario's start to its end, on bundled examples, so it needs no camera, class or drone. Where real equipment is unavoidable, it says so first.
- Someone new finishes it without other help, and ends with a file they could send.
- It teaches the quickest route, with its keys. Other routes come after the recap.
- A help page covers the variants, one-time setup, what can go wrong and how to fix it, and what agents can do.
- The tutorial opens from Help, from the command palette by the job's name, and from the screen where the job starts.
- `lutty-cli help` has the same job as a worked example, so an agent can learn it too.
- S1 on the phone has its own short guide inside Lutty Snap.

Tutorial and help ship **with** the capability, not after it, and change when it does. No tutorial describes something that isn't built. `lutty-cli tutorial check` validates the steps of every guide.

## What this says about priorities

These four gaps hold back the most scenarios:

| Gap | Scenarios | Plan |
|---|---|---|
| **iPhone material reaches Lutty by itself,** at the Mac and on the phone | S1, S2, S3, S4, S5, S10 | [Lutty Snap](../sony-a7c2/iphone-app.md) on the phone. Nothing yet for the Mac |
| **Speech to words, captions and caption files** | S5, S7, S8, S10 | [20](../20-captions-and-transcript-editing-NEXT.md), in part |
| **Drafts from agents, made while Lutty is open, and one place to approve them** | S3 to S5, S7 to S10 | [142](../142-automation-and-cli-NEXT.md), in part |
| **Proof on real equipment:** meeting apps, long recordings, the camera, the phone | S1, S4, S6, S7 | [Open issues](../../Docs/OPEN_ISSUES.md) |

**Films, exact frames and book proofs** are not a priority (owner, 25 December 2026). What is built stays.

## Using these in plans, audits and reviews

- **Plans** name the scenarios they serve and the target they move. Work outside them is still welcome.
- **Audits** follow one scenario from start to end on real material, and report steps, hands-on time, waiting time, wrong turns and the quality of the result. Compare with the quickest rival: the iPhone's Photos app, CapCut, Lightroom, or the meeting app itself.
- **Reviews** check the "must be true" list. Each line passes, fails or was not checked.
- **A scenario is well served** when it meets its target three times in a row on real material, and the owner prefers it to the rival.
- Measure before changing anything. [160](../160-workflow-benchmarks-NEXT.md) has the method. It covers S2, S4 and S7 in part, and lacks S3, S5, S6, S8, S9 and S10.

**Test material to collect once, kept outside the repository:**

| For | Material |
|---|---|
| S1 to S3 | 10 iPhone photos, including Portrait and Live. Five iPhone clips in 4K HDR. Five Sony photos and three S-Log3 clips |
| S4, S5 | One real day out from both cameras, about 200 photos and 12 clips, with the owner's own final choice |
| S6, S7 | One real or rehearsed class of 60 minutes or more, as a Lutty take and as Zoom and Teams recordings. Learners must agree, or be stand-ins |
| S8 | One ts-builder lesson that needs a 2-minute demo, and a later change to the software it shows |
| S9 | A few of the owner's own flights. See the [hardware log](../dji-avata-2/hardware-log.md) |

"Today" and "Biggest gap" were corrected after the [investigation](investigation.md) of 25 December 2026. It used test files, not the owner's own, and tried nothing in WhatsApp, a real call or a real camera.
