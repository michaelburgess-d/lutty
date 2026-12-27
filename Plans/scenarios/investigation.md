# Core scenarios: what to fix first

25 December 2026. Six investigators tried the ten [core scenarios](README.md) on `main`. This is what held up when their findings were checked again.

**In short:** no scenario passes in full. Most everyday trouble is in getting files in and out, not in the editing.

**Update · 27 December.** This investigation records the earlier build. The owner chose assisted editing and a warning for v2.3.0. Item 1 remains a known limitation. See [Remove Regions](../12-remove-regions-NEXT.md) for the advanced v2.4 workflow.

## 1. The ten scenarios today

Steps were counted from the code, and timings measured on test files on a busy Mac. Nothing was tried in WhatsApp, in a real call, or with a real camera or phone.

| | Target | Today | Pass? | Biggest gap |
|---|---|---|---|---|
| **S1** Snap and send | At the Mac: 3 steps, 5 s. Away: 10 to 15 s | At the Mac: Sony 3 steps, iPhone 7 to 9. Away: nothing | Only Sony at the Mac, on paper | The phone |
| **S2** Trim and send | 5 steps, export in 5 s | 7 steps, or 9 with a look. 15 s of 4K HDR exports in 5.4 s | No | Getting it into WhatsApp |
| **S3** Instagram version | 6 steps, nothing chosen twice | About 10 steps. From the Camera page, all is done again | No | No record of what was shared |
| **S4** A day out | 5 minutes for 200 files | About 145 choices for 204 files, before styling | No | Order, then choosing |
| **S5** Key moments | First cut in 2 minutes, of real moments | About 40 s for a 30 s video, made of slices | Speed yes, content no | The Reel ignores Moments |
| **S6** Teach live | 2 actions, 15 s, readable code | 2 actions at best, usually 5. Not timed | No | The shared screen can freeze unnoticed |
| **S7** After class | 10 minutes for each hour taught | A draft in seconds, but no captions, and hiding learners fails | No, and unsafe | Privacy |
| **S8** Course clip | 10 minutes, passes the course check | 2 of the 5 course files | No | Cutting a whole take, then captions |
| **S9** A flight | 6 steps | 10 or 11 steps on real clips | No | Recognising the drone |
| **S10** Drafts waiting | 7 in 10 approved | No drafts exist. An agent got 1 of 5 jobs right first time, and 3 of 5 after correcting itself | No | Nowhere for drafts to wait |

## 2. What to fix, in order

Item 1 leads because only it can harm other people. The rest are in order of how much they improve your week for the work they take. "Started" and "written" mean code on a branch, read but not tested here.

| | What goes wrong | Smallest fix | Size | Who | It worked when |
|---|---|---|---|---|---|
| **1** | Participant detection can miss people and labels | Review the result before sharing. [Owner decision](../../DECISIONS.md#7-agents-sharing-and-teaching) supersedes the release hold. | Advanced | Record | Check the warning even after resolving the last question |
| **2** | **Sending to WhatsApp takes too many steps.** It isn't in the Mac's Share menu | One **Copy for WhatsApp** command that exports and copies. *Started:* a Copy button after exporting, which helps photos but saves nothing for clips | A day | Shoot | Open, start, end, copy, then `⌘V` in the chat |
| **3** | **The shared screen can freeze for learners** while Lutty says it is ready | Restart it once, then clear it and warn you. *Written, but ignored while you are also recording* | Hours | Record | A stopped screen recovers or warns you within seconds, recording or not |
| **4** | **The class setup isn't remembered, and the Zoom advice is wrong.** Lutty recommends a setting meant for full-screen video, which can blur code | Remember the screen (*written*) and the last teaching layout. Reverse the advice, also in the new teaching guide | Hours | Record. Collections for the guide | Open, Go On Air: same screen and layout |
| **5** | **Avoidable trouble in class:** the Mac may sleep, analysis keeps running, messages show, a lost camera is replaced by another | Stay awake, pause other work, warn about notifications, never switch camera unasked (*started*) | A day | Record | Each is tried in the rehearsal |
| **6** | **Cutting a class or take breaks it:** long black stretches, or camera and screen out of step | One cut for every file of the take, moving the layout too. *Started:* no button or command yet | Days | Record | After cutting a break and a sentence, nothing is black or out of step |
| **7** | **iPhone photos have no quick way onto the Mac** | Photos and iPhone as sources on the Camera page. *Started, plan 191* | Days | Collections | Clipboard in 3 steps |
| **8** | **Away from the Mac there is nothing** | Lutty Snap, stages 0 to 2 | Weeks | Lutty Snap | 19 of 20 real shares work first time, within 2 taps of the Photos share button |
| **9** | **Exports mislead or hang.** A failed one reports success to an agent, and one waited for ever | Report failure (*written*). Stop one that makes no progress for 60 s, and retry once. Let the command name its file | A day | Protect | A broken clip gives an error, and a stalled export ends by itself |
| **10** | **Two cameras come out in file-name order** | Order by time taken, with a correction for each camera. *Written* | Hours | Shoot | One matched pair puts the whole day in order |
| **11** | **WhatsApp video is softer than it needs to be,** and no one says when a clip is too big | Use the space allowed, 720p everywhere, and warn on the export card. Test the limit first | A day | Shoot | Your test clips arrive, and look better side by side |
| **12** | **Nothing leads back to what you sent** | One **Shared** list that reopens the edit and keeps the original | Days | Shoot, with Lutty Snap's format | Saturday's photo reopens on Tuesday, after the card is wiped |
| **13** | **An agent's work has nowhere to wait** | A Drafts folder with a simple list (decision 1). Undo for agents' changes is *written* | A day | Protect | "What's ready?" lists drafts with pictures |
| **14** | **Reels use slices, not moments** | Find Moments first, use them whole, and allow several from one recording. *Partly started* | Days | Shoot | The Reel keeps the spoken sentence, not the louder wind |
| **15** | **No captions, named chapters or course files** | Captions (*files written*), chapters from class marks, then a **Course Clip** export with fixed names | Days | Protect. Record for chapters | The ts-builder check passes, twice |

**Next:** suggest ten varied photos in Cull, zoom with one key while teaching, and recognise the drone (plan 184). **Real drone clips, checked later the same day,** need neither DJI's colour file nor steadying: see the [hardware log](../dji-avata-2/hardware-log.md).

**Where scenarios meet, which nobody had covered:**
- **S1 to S3:** the only original may still be on the card, so the Shared list must keep a copy.
- **S2 to S3:** a first clip lives in an untitled project. Discarding it on quitting loses the trim.
- **S6 to S7:** Lutty's own recording is the safer route, because learners appear only if the call is on the screen you record. It is also the one that goes out of step when cut.
- **S7 to S8:** clips cut straight from a Zoom recording skip the hiding of learners. Cut them from the checked catch-up video.

## 3. Decisions only you can make

**All six recommendations were approved on 25 December 2026.** They are recorded in [DECISIONS.md](../../DECISIONS.md).

1. **May agents leave work in a Drafts folder?** The stream rules currently leave out drafts with approval states. *Recommend yes, in the smallest form:* an ordinary project, plus one small file saying what was asked, what was decided and whether it is ready. No revisions or approval history.
2. **Should the Shared list keep a copy of each original?** *Recommend yes,* with its size shown. A Sony RAW is about 35 MB.
3. **Which photo comes first: the newest, or the five-star ones?** *Recommend the newest.* You have usually just taken it.
4. **Lutty Snap needs Xcode, your phone plugged in once, and later a paid Apple account (US$99 a year).** *Recommend the first two now,* and paying when the two-week trial starts.
5. **Hold back tidied class recordings?** Superseded on 27 December by the assisted editing decision.
6. **Live zoom before the larger cursor in plan 119?** *Recommend yes.* It does more for small code.

## 4. What only you can settle

- [ ] **WhatsApp on the Mac:** paste an exported photo and an MP4. Do they arrive as a photo and a video? Also try Open With › WhatsApp on a video.
- [ ] **WhatsApp's limit:** send clips of about 15, 40, 70 and 100 MB. Which arrive, and how do they look?
- [ ] **A 15-minute Zoom rehearsal** with a second device, using [this timetable](rehearsal.md). Teams another day.
- [ ] **30 minutes of recording:** do sound and picture stay together?
- [ ] **The Sony on your hotspot,** from shutter to chat.
- [ ] **iPhone files:** Portrait, Live and Dolby Vision.
- [ ] **One real day from both cameras,** with your own final choice.
- [ ] **A Zoom and a Teams recording,** with people who agreed or stand-ins, some with cameras off.
- [ ] **Enhance on your own grey-sky photos.** It drained one test clip.
- [x] **A few Avata 2 clips.** Done on 25 December.

## 5. Corrections

These have been made in both files.

**Scenarios file**

| | Change |
|---|---|
| **S1** | *Today:* iPhone photos at the Mac take 7 to 9 steps. `camera latest` also needs a folder. *Must be true:* for WhatsApp, keep the original shape, with a crop one step away |
| **S2** | *Target:* replace "share, choose" with "copy". WhatsApp isn't in the Share menu. *Today:* 7 steps, then 5 for the next clip. *Gap:* the way out, then quality |
| **S3** | *Gap:* Camera-page shares leave no edit either |
| **S4** | *Today:* the 2.5 s starts after choosing. Add the 145 choices. *Gap:* add order and choosing |
| **S5** | *Gap:* Moments found the right part in testing. The Reel ignored it |
| **S6** | *Target:* name the layout. 14-point code reads well in Screen, and needs about 18 beside a camera. *Gap:* Lutty doesn't notice when the learners' picture stops |
| **S7** | *Today:* blurring other people is unreliable. *Gap:* privacy, then cuts, then words |
| **S8** | *Today:* cuts work on one file, not a whole take. *Gap:* remove "the rest is mostly there". ts-builder only warns about a missing transcript |
| **S9** | *Today:* flat clips export flat. DJI's colour file can already be added as a look |
| **S10** | *Gaps, in order:* nowhere for drafts, wrong results that look right, nothing starts work, Apple Photos, open projects. An agent can already copy an open project |

**Plan 190, Lutty Snap**

- **Status:** work has started, and already fences off more Mac-only files than the four listed.
- **Stage 0:** test all of about 72 image kernels on the phone. One look could pass while others fail.
- **Stage 1:** record shares from here, not stage 3, or the trial's can't be found again.
- **Stage 4:** plan 191 now covers iPhone photos on the Mac.
- **"Done when":** a post needs a cover and caption, and no stage adds them. Leave those to the Mac.
- **Checks:** compare HDR photos as well as clips. Treat 16 MB as unproven.
- **Sony:** give it a date, and a fallback if the camera can't send to the phone.

---

## Appendix: every Blocker and Major

**Verdicts:** 47 findings. **34 confirmed, 11 partly right, 2 can't be settled here, none wrong as a whole.** Several claims inside them were wrong, and are listed after the tables. Four pairs are the same finding reported twice, so there are 43 separate problems.

**Evidence:** *run* means repeated for this check. *Read* means confirmed in the source only. State of branches is as at 11:30 on 25 December, and changing quickly.

### Blockers

| | Finding | Verdict | Evidence |
|---|---|---|---|
| S7-1 | Learners shown with Hide Others on | Known limitation, release hold removed | *Run.* At 5:15 in the 12-minute test class, a learner's face and name fill the frame. The app takes 8 samples at any length and drops a layout seen once. Correction: the flag that stayed "false" is only a suggestion to turn Hide Others on, not a safety check. With 120 samples every layout is found, but the learner is still shown. A fuller fix is being written |
| S7-2 | Cutting a break blanks the picture | **Partly right,** still a Blocker | *Run.* Cutting 100 s left 260 s of black in a 620 s video, reported as a success. Correction: the picture comes back later. The rule that causes the black also prevents wrong crops, which could show learners, so it must stay |
| S8-1 | A cut puts camera and screen out of step | **Confirmed** | *Run.* After a 5 s cut in the camera file, camera second 15 plays beside screen second 10. No warning |
| S10-2 | Nowhere for drafts to wait | **Confirmed** | *Read.* A project made by the command line isn't in the recent list, and there is no list of drafts |

### Majors

| | Finding | Verdict | Evidence |
|---|---|---|---|
| S1-1 | Only the Camera page can copy a finished picture | **Confirmed** | *Run and read.* One caller for the copy code. WhatsApp installs no share extension. Copy button since written |
| S1-2 | No quick way in for an iPhone photo on the Mac | **Partly right** | *Read.* True on `main`. Plan 191 is a better answer than the suggested menu bar drop |
| S1-3 | Nothing away from the Mac | **Confirmed** | *Read* |
| S2-1 | Three steps too many on the way out | **Confirmed** | *Read.* Same cause as S1-1 |
| S2-2 | A 16 MB limit holds quality down | **Partly right** | *Read.* The limit and low rates are in the code. Quality scores weren't repeated. WhatsApp's limit is unproven: sources disagree, and none is official for the Mac |
| S2-3 | An oversized clip is exported without a warning | **Confirmed** | *Run.* 180 s gave 29.4 MB. The plan mentions it, the export doesn't |
| S3-1 | Nothing leads back to what was shared | **Confirmed** | *Read.* The export list is lost on quitting |
| S3-2 | Instagram presets don't follow the subject | **Confirmed** | *Read;* exports were made but not inspected. Fix since written |
| S3-3 | One crop per photo | **Confirmed** | *Run.* After a 4:5 crop, the WhatsApp export is 864 × 1080 |
| S3-4, S10-3 | Undo is lost in projects | **Confirmed,** twice | *Run.* Empty history and "Nothing to undo" after an edit. Fix since written |
| S4-1 | Style & Send uses file-name order | **Confirmed** | *Run.* All Sony, then all iPhone. Fix since written |
| S4-2 | A wrong clock can't be corrected | **Confirmed** | *Read.* Fix since written |
| S4-3 | Nothing proposes the best eight | **Confirmed** | *Read.* The 145 count wasn't repeated |
| S5-1 | The Reel ignores Moments | **Confirmed** | *Run,* new clip. Moments chose the sentence at 6 to 12 s. The Reel chose noise at 35 to 50 s |
| S5-2 | A wrong shot can't be fixed in the Reel | **Confirmed** | *Read* |
| S5-3 | One recording gives one shot | **Confirmed** | *Read.* Decide this before Edit for Me merges, because it changes how Reels are saved |
| S6-1 | The screen can freeze for learners | **Confirmed** | *Read.* It restarts only when you switch apps. Not tried on air |
| S6-2 | Choose Screen… forgets | **Confirmed** | *Read.* Saved as "none" |
| S6-3 | Default layout too small, Zoom advice wrong | **Partly right** | *Run,* rescored. 14-point dark code: Screen 96 to 98 %, Presenter 79 to 93 %. Light code: about the same in both. 18-point: fine in all. The Zoom setting's effect needs the rehearsal |
| S6-4 | Notifications reach learners | **Confirmed** | *Read.* Only Lutty itself is left out |
| S6-5 | No key zooms or highlights | **Confirmed** | *Read.* Known, plan 119 |
| S6-6 | A lost camera is replaced or frozen | **Confirmed** on `main` | *Read.* Looks fixed on the recording branch. Check it on air |
| S6-7 | Sleep isn't held back on air | **Confirmed** | *Read.* Closing the lid needs the rehearsal |
| S6-8, S10-9 | Background work runs during class | **Confirmed,** twice | *Read* |
| S7-3, S10-10 | Learners without cameras taken for the screen | **Can't be settled here,** twice | *Run.* It happens on flat stand-in tiles: code shrinks to one corner. A real recording with cameras off would settle it |
| S7-4 | Marks don't become chapters | **Confirmed** | *Read.* Marks have no names |
| S7-5 | Tidy doesn't lift a quiet learner | **Confirmed** | *Read.* Tidy doesn't use the new Level Dialogue |
| S7-6 | No captions or word-based cuts | **Partly right** | True on `main`. Transcript editing and caption files are on branches. No list of technical terms was found |
| S8-2 | No captions, transcript or course entry | **Partly right** | As S7-6. The course entry is on no branch |
| S8-3 | A re-export makes a second file | **Confirmed** | *Read.* `join-1.mp4` beside `join.mp4` |
| S8-4 | Nothing links a clip to its project | **Confirmed** | *Run.* The exported file holds only a date |
| S8-5 | One step can't be replaced | **Partly right** | A first version for the voice is on a branch. Replacing the screen isn't |
| S9-1 | Flat drone clips stay flat | **Confirmed** | *Read.* No D-Log M profile. Real clips are needed to judge colour |
| S9-2 | The drone's top folder looks empty | **Confirmed** | *Run.* "0 files", with no hint |
| S10-1 | A failed export reports success | **Confirmed** | *Run,* with a missing original and a broken clip. Fix since written |
| S10-4 | An export can hang for ever | **Partly right** | The recorded sample shows it stuck in loudness measurement. Not repeated: once in more than 33. A busy Mac isn't the whole cause, since others finished meanwhile |
| S10-5 | Enhance can make a picture worse | **Partly right** | *Run.* True for one grey sea clip. Three lavender clips improved. Your photos decide |
| S10-6 | Editing one file, exporting another | **Partly right** | *Run.* It works as designed, but silently. Naming the file is still worth doing |
| S10-7 | Help lists commands, not jobs | **Confirmed** | *Run.* `help export` is an "Unknown command" |
| S10-8 | Exports refused while the project is open | **Confirmed** | *Run.* An agent can copy the open project and export that |

### Claims and fixes that were rejected

- **"Blank for the rest of the video"** (S7-2). It comes back.
- **"Presenter scores far below Screen"** (S6-3). The low scores came from reading lines in the wrong order. Presenter is weaker for small dark code, not unusable.
- **"A busy Mac caused the hang"** (S10-4). See above.
- **"Auto-frame ignores the shape you ask for"** (S10, Minor). Its shape mode always returns that shape.
- **"Undo needs only better documentation for now"** (S3-4). It has to be fixed before agents leave drafts.
- **Copy from the menu bar drop** (S1-2). Plan 191 does it with fewer new parts.
- **Taking more samples as the fix for learners** (S7-1). It finds the layouts but still shows the learner.
- **A new saved version for each crop, straight away** (S3-3). The automatic crop at export solves the usual case.

Of the roughly 21 Minor and Polish findings, 8 were spot-checked. Seven were right and one partly wrong (Auto-frame). The rest were not checked.

### Fixes already handed to the streams

| Fix | Verdict |
|---|---|
| Copy for WhatsApp | **Incomplete.** Good for photos. For clips it saves no step, because Finder already opens with the file selected. Style & Send still sends video at 480p |
| Instagram presets that follow people | **Right.** Photos without people are cropped in the middle, so show the crop before exporting |
| Order taken, with a clock correction | **Right** |
| Reels using Moments | **Incomplete.** It shortens them, doesn't find them on new files, and allows one shot per recording |
| A stopped screen on air | **Incomplete.** Ignored while recording |
| Choose Screen… remembered | **Right.** A single window probably won't be found again after its app restarts. Displays and apps should be |
| New streams start on Screen | **Fine, low value.** Each new project ignores the layout you last taught with, against rule 3 |
| Failed exports report failure | **Right** |
| Undo in projects | **Right.** Written, and it refuses to undo over a change made since in the app |
