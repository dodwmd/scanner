# Backlog

Priority: P0 = blocks a Play release or loses user data, P1 = needed for a product people want, P2 = later.
Size: S under half a day, M a day or two, L more. Status is updated as items ship.
"Needs user" = blocked on an account, domain or decision (see DECISIONS.md).

## Shipped in this batch

### B-01 Own app icon (adaptive + themed)  P0 S  [done]
As a user I recognise Meshwalk on my home screen. The app still uses the Flutter default icon.
- Adaptive icon (foreground/background) + monochrome layer for Android 13+ themed icons, legacy PNGs, 512 px store icon.
- Verified visually on the emulator launcher.

### B-02 First-run onboarding and permission explanations  P0 M  [done]
As a new user I understand in three screens what the app does and why it wants the camera before the system dialog.
- Three pages (what it does, how to capture, what happens to your photos), skippable, shown once, reopenable from About.
- Camera rationale shown before the OS prompt; if denied, the capture screen explains and offers "Open settings".
- Respects text scale; each page readable at 200 %.

### B-03 Sample model to try without a server  P1 M  [done]
As a curious user with no server I can open a 3D model and use the viewer.
- Empty state and scan list offer "Try a sample"; opens a bundled GLB (labelled as a sample) in the viewer, offline.

### B-04 About, privacy and licences screen  P0 S  [done]
- Version, plain-language "what happens to your photos", privacy policy text, open-source licences, replay intro.
- Public policy URL still needed (Needs user, B-09).

### B-05 Empty/error states and plain wording  P1 S  [done]
- Capture: denied/permanently denied/no camera states with a clear next step.
- Scan list: "Server unreachable", failed jobs explain what to do; server settings dialog uses plain labels.

### B-06 Accessibility pass  P1 S  [done]
- Shutter and coverage ring have semantic labels; touch targets at least 48 dp; works at large text scale.
- Not done: TalkBack walk-through on a real phone, contrast audit of every colour pair.

### B-07 Remove location permission  P0 S  [done]
- No location permission or dependency; simpler privacy story. Old scans keep their stored (null or old) metadata.

### B-21 Scans survive a crash or corrupt session file  P0 S  [done]
- session.json is written atomically; a missing/truncated file rebuilds the scan from the photos on disk; one bad scan no longer blanks the list. Tests in `session_recovery_test.dart`.
- Not done: low-disk handling while capturing (B-19).

## Next (not started)

### B-08 Real-phone verification sweep  P0 M  (Needs user: a phone)
Viewer with a 200 k face model, compass accuracy, blur threshold, Auto walking threshold, camera preview layout,
16 KB page-size device test, TalkBack. Everything in README "Not verified".

### B-09 Privacy policy hosted at a public URL  P0 S  (Needs user: domain or GitHub Pages decision)
Draft exists (PRIVACY_POLICY.md). Play requires a URL even for apps that collect nothing.

### B-10 Hosted backend over TLS with per-user auth  P0 L  (Needs user: hosting, domain)
Today: one shared token, self-hosted, cleartext allowed. Needed: HTTPS only, per-install or per-account tokens,
quotas, job retention/pruning, queue fairness, a way for users to delete their data (Data safety form asks).
Cleartext flag removed from the store build.

### B-11 Crash reporting and analytics-free diagnostics  P1 M
Play Console Android vitals first; optional in-app "send diagnostics" the user triggers. Decide SDK vs none.

### B-12 Real sample scan  P2 S
Replace the synthetic sample with a real, redistributable scan (own room) once a phone capture is verified.

### B-13 Notification when a model is ready  P1 M  [done, no account needed]
Uploads add the job to a persisted "waiting" list; a WorkManager task (about every 15 min, network required) polls the server and shows a local notification, then stops itself when nothing is waiting. Asks once in plain words, then Android's own dialog. Old finished scans never notify.
- Verified on the emulator against a stub server: dialog, permission, notification shown for the right scan, waiting list cleared, no duplicate. Logic unit-tested (`watcher_test.dart`).
- Limits: up to ~15 min (often longer under Doze/battery saver) delay, not instant; no tap-to-open-model (opens the app); small icon not re-checked after switching to the monochrome mesh; not run on a real phone/OEM battery managers. `workmanager_android` still applies the Kotlin Gradle plugin (Flutter warns this will break in a future release): re-check on Flutter upgrades.
- Instant push would need FCM (Firebase account, SDK, Data safety item): not done.

### B-14 Guided "fill the gaps" re-scan  P1 M  [done; real-phone accuracy unverified]
After a coverage check the viewer says how bad it is (looks complete / a few gaps / big gaps), what to do, and which compass directions have no photos at all; the capture screen keeps a "Last check: 8% gaps, 3 new photos since" line.
- Done and verified on the emulator against a stub server; logic unit-tested (`guidance_test.dart`).
- Pointing at the pink areas: the check pipeline now turns the biggest gap patches into compass bearings, height and surface (floor/ceiling/wall) and the app says "Biggest gaps: the floor to the east and the north-west side, high up" and marks them as pink dots on the capture ring. Method: the SfM frame is tied to the real world by fitting the phone's recorded compass headings to the camera poses (up = normal of the plane the camera view directions lie in; one yaw offset). If the fit is weak (R under 0.85 or under 15 photos with headings) it reports nothing and the app keeps the generic advice.
- Verified: unit tests on synthetic cameras (offset recovery, 20 degree compass noise, junk headings rejected); on the real 88-photo job the fit gave R=0.94 with 19 degrees of scatter (real phone headings against real camera poses); the whole `coverage.py` run on a real 128-photo mesh with headings simulated from the poses produced sensible floor/ceiling patches (bearings there are circular by construction, so that run checks the plumbing, not accuracy). Emulator: advice text and ring dots against a stub server.
- Not verified: that the bearing is right on a real check job end to end (needs a phone scan through the check pipeline); phones held in odd poses or magnetometer interference will lower the fit and silently fall back. Distance to the patch is not reported (SfM has no scale).

### B-22 Scan report after a build  P1 S  [done]
The pipeline writes `report.json` (photos sent, blurry, used, left out as a separate fragment, unmatched, number of COLMAP models); the server passes it on the job; the viewer shows "Used 86 of 90 photos" with plain advice when the scan is not clean, and a report icon always. Checked against the three real jobs on disk (88 of 90 used with a 3-photo fragment, matching the case seen). Unit-tested; emulator-verified against the stub pipeline.

### B-23 Phone-friendly model  P1 S  [done]
The pipeline also writes `model_small.glb` (textures shrunk to 1536 px and re-compressed, geometry untouched); the real 44.8 MB model becomes 7.4 MB. The app views the small copy and downloads the full model only when the user shares. Falls back to the full model on older servers. Verified in the podman image on the real model; emulator checked that viewing fetches the small file and sharing fetches the full one. Not measured: real-phone load time and memory.

### B-24 Fast coverage check: shrink photos on the phone  P1 S  [done]
The coverage check now uploads 1024 px copies (native Kotlin decode at reduced size, JPEG 85, orientation and focal length kept) instead of the originals; originals are never touched, a photo that cannot be shrunk is sent unchanged. 12 photos of 4000x3000 (47 MB) became about 1 MB of copies; on the emulator (debug build, slow CPU) preparing them took about 3 s. At 10 Mbit/s up that is roughly 38 s of upload saved per 12 photos. Full builds still upload the originals (texture quality depends on them). Unit-tested with an injected shrinker; native path verified on the emulator only.

### B-39 Per-photo sync instead of a zip upload  P1 M  [done; real phone untested]
As a user on a flaky connection I never re-send photos the server already has, and adding photos to a scan sends only the new ones.
- The app hashes the photos (cached by size and modified time), sends a manifest, and the server answers with the files it lacks. Files go one at a time to a temp file, are checked by size and sha256, then renamed into place; a cut connection continues from the bytes the server kept. A separate build call starts the (always full) reconstruction and refuses while any file is missing.
- Adding photos syncs into the same job and rebuilds; photos deleted on the phone are deleted on the server. Changing the photos wipes stale intermediate results; an unchanged scan keeps its finished stages on retry.
- Progress shows "Sending 12 of 30 photos" with bytes; a job left half-synced shows "Upload paused, 12 of 30 photos" after a restart. The screen stays awake while sending; resume is a tap on upload.
- Check coverage uses the same sync with 1024 px copies (no zip). The zip upload, its server endpoints and client code are removed; servers older than api 3 are told to update. "Export zip" stays as a share feature.
- Server keeps token auth, the 507 disk guard, the upload and per-file caps, retention, restart recovery and the single worker.
- Verified: server tests (50), Dart tests (fake server with cut connections, a silent socket, lost responses, corrupt photos, add/remove photos, resume offsets), the Dart client against the real server, and a real run on the emulator against a separate server instance with 30 real photos (53 MB): the app was force-stopped mid-upload (10 of 30 sent, one photo half-sent), the card read "Upload paused, 10 of 30 photos" after relaunch, the server was restarted too, then one tap sent only the remaining 20 (the half-sent photo continued from its saved bytes), built, and all 30 photos on the server were byte-identical to the phone's. Then 3 photos were added to the same scan: only those 3 and the session note were sent, and the same job rebuilt (33 photos).
- Found by that run and fixed: a retry right after a dead connection was refused as "busy" until the server's 120 s socket timeout, and the client hung writing a body the server had already refused. Now the newest request takes over a file, bytes are saved as they arrive, the server reports how much of a half-sent file it holds, and the client gives up on a silent connection after 30 s.
- Not verified: a real phone on mobile data, Doze/power save with the screen off (no foreground service yet, so Android may still pause a long upload; it resumes on the next open), and Check coverage through the new path on the emulator (covered by unit tests only). "Rebuild" on an unchanged scan sends nothing and reuses the server's finished stages.

### B-25 Capture coaching  P1 S  [done]
"Getting a good scan" sheet the first time the camera opens (move not just turn, overlap, texture, light, hold still), reopenable from a help button; a live coach line on the preview: where to stand, "turn toward the empty part of the ring: N directions to go", "full circle: take a few steps sideways and go again", then "tap the grid button to check for gaps". Logic and sheet unit-tested; shown on the emulator. Whether it raises first-scan success on real phones is unmeasured.

### B-26 Export for desktop tools (OBJ) and a cleaner GLB  P2 S  [done]
The pipeline also writes `model_obj.zip` (model.obj, model.mtl, textures copied untouched from the GLB, y-up, bad UVs cleaned); the viewer's share button offers "GLB" or "OBJ zip for desktop apps". Checked on the real 222k-face model: same face count and bounds as the GLB, all 8 textures attached, loads in trimesh. Along the way: OpenMVS puts every atlas after the first in a base64 data: URI buffer, which `finalize_glb` ignored; GLBs are now folded into one BIN chunk (the real model went from 44.8 to 43.0 MB, and tools that read only the BIN chunk now work). Not verified: opening the OBJ in Blender/MeshLab by hand; PLY not offered (OBJ covers the same tools).

### B-27 Plain-language progress and failures  P1 S  [done]
Processing shows "Step 3 of 9: Working out where each photo was taken" with a progress bar (rough, step-based, not a time estimate: no timing data to promise an ETA); failures show what went wrong and what to try (lined-up failure, out of memory, server disk full, missing tool, surface step) instead of "exit 1: ...". Unit-tested mapping; raw server text is never shown in the card. Not done: a real time-remaining estimate (needs per-stage timings from real runs).

### B-28 Add photos and rebuild  P1 S  [done]
Scan menu: "Add photos" (reopens capture on the same scan, gap dots and last-check line intact) and "Rebuild the model" ("Rebuild with N new photos" once photos were added). The card says "Model ready · N new photos". A rebuild uploads a new job and then deletes the old one from the server. The photo count of each upload is stored in session.json (older scans make no claim). Emulator-verified against the stub server (new job created, old removed); counting and persistence unit-tested.

### B-29 Scan management  P2 S  [done]
Rename (dialog, 60 characters, saved to session.json), sort (newest, oldest, name, largest) and a storage line ("3 scans, 91 photos, 18 MB on this phone") on the scan list. Not done: search and bulk delete (little value under about 20 scans).

### B-30 Server operations: status, retention, disk guard, test connection  P1 S  [done]
Server: authed `/status` (api version, queue, free disk, upload limit, retention), `/health` now reports the api version; optional `SCANNER_RETENTION_DAYS` deletes finished jobs older than N days hourly (default off: keeping or deleting a user's models is the operator's call; running, queued and unfinished jobs are never touched); uploads are refused with a plain 507 when free disk is under 3x the upload size. App: "Test connection" in server settings says reachable / wrong token / older server / newer than the app / low disk, in a sentence. Server tests (23) and client tests cover each case; emulator-verified ("Connected. The server is idle, 40 GB free."). Not done: a standalone status screen (the dialog covers the need), per-user quotas (needs accounts).

### B-31 Fewer holes in finished models  P1 S  [done, measured on one scan]
Low/medium/high builds now pass `--close-holes 150` to ReconstructMesh (default was 30); the coverage check keeps 30 so real holes still show as gaps. Measured on the real 128-photo `out/south-low` dense cloud (same input, only the option changed): open border edges 5140 -> 3503 (-32%), surface area +6%, build time unchanged. 500 was tried and rejected (border -52% but +37% surface, i.e. large invented patches). `--free-space-support 1` gave fewer fragments (296 -> 233) but less hole closing; not adopted. Not done: judged only by border/area counts on one outdoor-ish scan, not by looking at textured renders of indoor scenes; blank-wall patchiness is a photo-overlap problem the coaching tries to prevent, not something meshing fixes.

### B-32 Time-remaining estimate  P1 S  [done; needs real builds to have data]
The server times every stage of each finished build (not retried ones) in `timings.json` (last 50) and, while a job runs, estimates seconds left: median seconds-per-photo of the same quality for the current and later stages, scaled by this scan's photo count; the card shows "Working out where each photo was taken · about 4 min left". With no history for that quality/stage it shows nothing extra (steps only), so a new server never invents a number. Unit-tested (scaling, same-quality only, never negative, no-data cases). Not verified: accuracy on real builds (no history exists yet; the first build of each quality has no estimate).

### B-33 Fault handling in the scan list  P1 S  [done]
Fault-injected on the emulator against the stub server. Before: a revoked token or a job deleted on the server marked the scan "Failed" with a retry that could not work. Now: token rejected (401) shows a banner "The server rejected your access token ... Your scans are safe" with a Fix button and leaves scan states alone; a job gone from the server shows "Not on the server any more" and the upload button rebuilds it; server down shows "Server unreachable, retrying" (already worked) and recovers on the next poll. Classification unit-tested (`classifyPollError`). Not injected: a server that dies mid-upload (covered earlier by the resumable-upload tests) and mid-download of a model.

### B-34 Large-text pass  P2 S  [done]
Checked at 180% system font scale on the emulator: scan list, capture, viewer, server settings, About. Fixes: status chips wrap to two lines instead of cutting "Not on the server any more"; the insecure-HTTP hint in server settings shows up to four lines. Not checked at large text: onboarding, coverage-check sheet, server screen.

### B-35 Restarting the server must not orphan a running build  P0 S  [done]
Bug found on the real server: restarting server.py during a build left the old pipeline (and its container) running, and recovery re-queued the job, so two pipelines wrote the same work dir. Fix: the pipeline starts in its own process group and its pid/pgid are recorded in job.json; SIGTERM/SIGINT stops the group, stops containers labelled `scanner-job=<id>` (the pipeline adds the label from the SCANNER_JOB env var) and re-queues the job; recovery kills a still-alive recorded pipeline before re-queueing, only if /proc cmdline names that job's directory (pid-reuse guard). Tests with a sleeping stub (process group and child killed, bystander with a reused pid untouched, real SIGTERM run by hand). Not verified: a real podman container being stopped by label (no container run in tests); builds already running from before this change have no recorded pid, so the first restart onto this version cannot clean them up.

### B-36 Measure distances and set the scale  P1 M  [done; accuracy on real scans not verified]
As a person with a finished model I tap the ruler, tap two points on the model and read the distance; I set the scale once by typing one length I know (2.4 m, 240 cm, 8 ft 2 in) and every other measurement in that model is then in real units (metric or feet, remembered per model in `<model>.scale.json`). Why: photogrammetry has no absolute scale, so without this a "3D model of my room" cannot answer "will the sofa fit"; it is also the first feature that makes the model useful after the wow.
- Until the scale is set a measurement reads "2.31 (not to scale)" with a prompt; it is never shown as metres. The bundled sample is metric from the start.
- JS in the viewer page uses model-viewer's `positionAndNormalFromPoint`, shows two dots and a dashed line, ignores drags/pinches (only a still tap picks), reports a tap that misses the model. Dart owns scale, units, formatting, saving.
- Verified: unit tests (scale math, nonsense input, formatting, parsing, damaged file) and widget tests (panel states, dialog accepts "2.8 m" and 8' 2", rejects rubbish, reset). On the emulator with the sample room (true size known: window 1.4 m x 1.1 m, back wall 3.8 m): projecting known 3D points to the screen and picking them back returned 1.4000 m for the 1.4 m window width (exact), 1.088 m for the 1.1 m height (1.1%, one pixel at the window edge); points hidden behind a wall correctly pick the wall instead. Panel, dots, dashed line and scale dialog rendered correctly.
- Not verified: tapping two points by hand end to end on the emulator (its software renderer shows stale frames, so the picture lags the camera until the next touch; it does not affect a real phone, but I could not rely on it); accuracy on a real photogrammetry model. Honest expectation: after setting the scale on one long length, distances are good to a few percent on well-covered surfaces and worse near holes; a finger tap is about 1 px (a few mm to 1 cm on a room model) of extra error. The panel says "an estimate, not a survey".

### B-37 Share a picture of the current view  P2 S  [done]
Share menu now offers "Share a picture of this view" (JPEG of the 3D view on the app background, via model-viewer `toBlob`, sent to Dart in-process and handed to the system share sheet; nothing is uploaded by the app). Verified on the emulator: the system share sheet opened with the picture preview of the sample room. Not verified: pixel quality on a high-density phone screen, and very large screens.

### B-38 Fault-injection pass over the app flow  P1 S  [done]
Ran the app on the emulator against the demo server (own port) with faults: token revoked, job deleted on the server, server down, server restarted mid-build (graceful SIGTERM and simulated crash), download attempted while the server is down. Results: B-33 and B-35 came out of this; the restart case now ends with no orphan pipeline, the app shows "Server unreachable, retrying" and then "Model ready" on its own. Found and fixed: network errors showed raw socket text ("Download failed: Cannot reach server: Connection refused"); now "Cannot reach the server. Check your connection and the server address in Server settings." and the upload-interrupted message no longer doubles the full stop. Not injected: server dying mid-upload and mid-download of a large model (covered by resumable-upload tests only), and a real flaky mobile network.

### B-15 Account + purchase flow  P2 L  (deferred: no monetisation yet)

### B-16 Store listing assets  P0 M  [drafted: see STORE_LISTING.md]
Feature graphic, 2 to 8 phone screenshots, short and full description, privacy URL, content rating, Data safety.

### B-17 Localisation and left-to-right assumptions  P2 M
All strings are inline English; move to ARB before translating.

### B-18 Tablet / foldable layout  P2 S
Scan list is a single column; fine, but untested on large screens.

### B-19 Large scans: memory and disk  P1 M  [done for disk; memory untested]
- Capture measures free space (every 10 s): warns under 500 MB, stops Auto and refuses new photos under 150 MB with a plain message; a failed photo write no longer crashes and says earlier photos are safe.
- Scan cards show the photo size; export/upload checks there is room for the temporary zip first and says how much is needed; upload zips are deleted after upload and stale ones are purged at start (they used to double disk use).
- Verified on the emulator by filling its disk: low warning (334 MB), critical HUD message, upload blocked message, all at the real free-space numbers. Unit-tested parsing and thresholds (`storage_test.dart`).
- Not done: memory use of the viewer/zip on 200+ photo scans (needs a real mid-range phone); `df` is how free space is read (works on the emulator; unverified on OEM builds, falls back to "no check").

### B-20 Retry and cancel UX for uploads  P1 S
Cancel button for an in-progress upload; explicit "paused, will resume on Wi-Fi" state.
