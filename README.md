# Meshwalk

Android app (formerly "Scanner"; the repo and Dart package keep the old name) that photographs a space and turns the photos into a 3D model.

    pipeline/   photos (or app-exported zip) -> textured GLB (COLMAP + OpenMVS in a container)
    server/     job server (stdlib Python): photos synced one by one, GLB out, runs the pipeline
    app/        Flutter app: guided capture, per-photo metadata, zip export, upload + model download
    flake.nix   dev shells: default (Flutter + Android SDK), `.#emu` (adds emulator + API 35 image)

## Workflow today
1. Phone: **New scan**, then tap **Auto** and walk around the subject (or turn slowly on the spot at several positions):
   it shoots every ~12° of turn, or every ~2 s while you are walking, only when the phone is steady. Or tap the shutter yourself.
   Walk around the subject taking overlapping photos (watch the compass ring and
   the "hold steady" / blur hints), then tap the share icon on the scan to export a zip.
2. Either upload straight from the app: run `server/server.py` on the machine with the pipeline image
   (`server/README.md`), tap the cloud icon in the app, enter the URL + token, then the upload icon on a scan.
   Photos are synced one file at a time, each checked by hash: only what the server lacks is sent, so a screen lock,
   Wi-Fi drop or app restart continues where it stopped, and adding photos to a scan sends only the new ones.
   The cloud-download icon opens a server screen listing every job: view finished models, delete old ones.
   The list shows progress; when done, the model icon downloads the GLB and opens it in the in-app 3D viewer
   (orbit/zoom, share button; cached on the phone so it works offline afterwards).
3. Or move the zip yourself: `pipeline/reconstruct.py scan.zip out/ --quality medium --preview`
   (`pipeline/README.md`).

## App development
    nix develop                       # Flutter 3.50, JDK 17, Android SDK 35-37, NDK 28.2
    cd app && flutter test && flutter build apk --debug

Emulator without a phone (cameras are synthetic; no ARCore):

    export ANDROID_AVD_HOME=$PWD/.avd
    nix develop .#emu -c avdmanager create avd -n scanner -k "system-images;android-35;google_apis;x86_64" -d pixel_6
    nix develop .#emu -c emulator -avd scanner -no-window -no-audio -gpu swiftshader_indirect -camera-back emulated -port 5560

## Status
Verified: pipeline end to end on a public dataset (CPU) and on a real 45-photo phone capture (via the server);
upload, status, model download and the server screen from a real phone; resumable upload (real server + real
Dart client, and a fault-injecting fake); GLB texture embedding and y-up orientation (rendered South Building
upright); unit tests for compass heading, blur score, session storage, zip export.
Not verified: that the 3D viewer shows a real model on a phone (it showed a small test mesh on an emulator; the
texture/orientation fixes after that were checked by rendering, not in the viewer), resuming through a real screen
lock, compass accuracy, camera preview layout, blur threshold calibration, GPU path, `medium`/`high` on large
captures; auto-capture on a real phone (the walking threshold is a guess; tested on an emulator with simulated
sensors). Not built: automatic job pruning, TLS, ARCore poses, motion check during capture.

## Releases and signing
Tagging `vX.Y.Z` builds and publishes APKs/AAB (`.github/workflows/release.yml`). Every release is signed with the
same key (GitHub secrets `ANDROID_KEYSTORE_*`, `ANDROID_KEY_*`) so phones can update in place; a tag build without
the key fails instead of publishing a debug-signed APK. A backup of the keystore and passwords lives outside the
repo (`~/.android/scanner-release.*` on the dev machine): lose it and nobody can update the app, only reinstall.
SHA-256 of the certificate: `2C:68:54:66:78:B7:67:6E:8C:1F:7D:2C:AB:22:1F:6A:37:D9:D6:09:3F:5A:5C:E9:FD:29:33:9C:25:64:E1:3C`.

## Coverage check

In the capture screen the grid icon uploads the photos so far and builds a coarse model (`quality=check`:
640 px images, ~40k faces, a few minutes on CPU for ~90 photos). The result opens in the viewer coloured from
your photos, with **pink** where the mesh has holes or rims, where fewer than 2 photos see a surface, or where
the views are too close together to triangulate. Walk to the pink areas, take photos from different positions,
and check again. Limits: occlusion is not modelled (a surface seen "through" another counts as seen), the
percentages are approximate, and the check job is deleted from the server afterwards.
