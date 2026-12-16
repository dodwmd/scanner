# Play Store listing (draft)

Not published. Replace placeholders (see PLAY_STORE_READINESS.md) and re-check against the Play Console before use.
Length limits: short description 80 characters is confirmed on Google's asset page; title (30) and full description
(4000) limits are from memory, unverified: the Console enforces them.

## Title (max 30 characters)
Meshwalk: 3D Room Scanner

## Short description (max 80 characters)
Walk around a room, get a 3D model. Guided capture that shows what you missed.

(77 characters.)

## Full description
Meshwalk turns photos of a room or an object into a textured 3D model you can spin, zoom and share.

Most scanning apps leave you finding the holes at home. Meshwalk tells you while you are still there.

GUIDED CAPTURE
- Tap Auto and walk around, or turn slowly on the spot. Meshwalk takes a photo when the phone is steady.
- A compass ring shows which directions you have already photographed.
- Blurry photos are flagged so you can retake them.
- Your photos are saved on the phone as you go, even if the app is closed.

CHECK COVERAGE BEFORE YOU LEAVE
- One tap builds a quick rough model with the gaps painted pink.
- Plain advice: looks complete, a few gaps, or big gaps, and which directions have no photos.

A 3D MODEL YOU CAN KEEP
- View the finished model in the app, orbit and zoom, works offline once downloaded.
- Share it as a standard GLB file.

PRIVATE BY DEFAULT
- Needs the camera only. No account, no location, no ads, no tracking.
- Photos leave your phone only when you tap upload, and only go to the server you set.

GOOD TO KNOW
- Building the 3D model happens on a server. At the moment you need the address and access token of a
  Meshwalk-compatible server (a hosted service is planned). Capture, the coverage ring and the sample model work
  without one. [Rewrite this section when the hosted service exists.]
- Reconstruction takes minutes, depending on the number of photos and the quality you pick.
- Best results: even light, textured surfaces, 30 to 100 photos, slow steady movement. Mirrors, glass and blank
  white walls are hard for any photo-based scanner.

Support: privacy@example.invalid (placeholder)
Privacy policy: https://example.invalid/privacy (placeholder)

## Assets in `docs/product/store/`
| File | Use | Spec check |
|---|---|---|
| `feature_graphic.jpg` | Feature graphic | 1024x500 JPEG, no alpha |
| `01_scans.png` .. `06_privacy.png` | Phone screenshots (6 of 2 to 8) | 1080x2400 PNG, ratio 2.22 (limit 2.3), under 8 MB |
| `../../app/assets/store/icon_512.png` | App icon | 512x512 PNG |

Order and captions: 1 scan list, 2 3D model viewer, 3 capture with compass ring and last check, 4 coverage check
with advice, 5 intro, 6 privacy summary.

### How the screenshots were made, and what to redo
Taken on an emulator with a **profile** build (no debug banner), seeded by `tools/seed_demo.py` and a stub
pipeline `tools/demo_pipeline.py`:
- Photos are the emulator's built-in virtual room camera. Replace them with photos of your own room from a real
  phone before publishing (the virtual scene belongs to the Android Emulator; do not rely on being allowed to use it
  in a store listing).
- The 3D model and the pink gaps are the **synthetic sample room**, not a reconstruction. Play's metadata policy
  expects screenshots to show the real app; the UI is real, the model is not. Replace with a real scan result.
- The same photo repeated in every card, and "Living room / Kitchen / Garage" are demo names.

## Tester recruitment text (closed test)
"Meshwalk turns photos of a room into a 3D model. I need 12+ people to install the test build, open it at least
once every few days for two weeks, and tell me what is confusing. No account needed. [link]"
