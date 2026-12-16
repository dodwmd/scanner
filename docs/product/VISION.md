# Vision

## One line
Photograph a room or object with your phone and get a textured 3D model back, with the app telling you what
you missed before you leave the spot.

## Who it is for (first audience, to be validated)
People who need a 3D model of a real space and will not learn photogrammetry: renters and home owners
(furniture planning, insurance records, renovation quotes), small property/real-estate and trades people,
hobbyists who want to print or share an object. They own a mid-range Android phone, not a LiDAR scanner.

## The job
"I need a usable 3D copy of this place or thing, today, from my phone, and I want to know it worked before I
walk away."

## Why us
Most capture apps either give you a model with holes you find at home, or require a Pro phone sensor. Our
differentiator is the guided capture loop: compass coverage ring, steadiness/blur hints, Auto capture, and
the **coverage check** (a fast coarse reconstruction that paints gaps pink while you are still on site).
Reconstruction runs in the cloud (COLMAP + OpenMVS), so any phone with a camera works.

## First five minutes (success definition)
1. Open the app, see what it does in three screens, and try a sample model without any setup.
2. Start a scan; permission requests are explained before the system dialog appears.
3. Take 30+ photos with live guidance; nothing is ever lost, even if the app is killed.
4. Check coverage, fix the pink areas, upload.
5. Get a push-free but obvious "model ready" state and open it in 3D.

Today steps 1 and 5 are weak: no onboarding, and the only backend is a self-hosted server you must configure
by hand. That is fine for the builder, not for a consumer.

## What brings people back
Models they keep and share (GLB share exists), the second scan being faster than the first, and "Model ready"
being reliable. Re-scan to fill gaps in an existing scan is the natural next feature.

## What they would pay for (decision deferred, no monetisation is built)
Hosted reconstruction: cloud minutes/credits, higher quality tiers, longer retention, faster queue. Free tier
candidate: capture, coverage check, sample model, a small number of reconstructions. Pricing is decided after
the product is ready and we have real usage and cost-per-job numbers.

## Principles
- Never lose the user's photos. Capture works offline; upload is resumable.
- No jargon: say "3D model", "server" only where unavoidable, never "SfM", "mesh", "COLMAP".
- Honest quality: say what is covered and what is not; never promise results we cannot verify.
- Privacy by default: collect the minimum. Photos of someone's home are sensitive.
- No ads, no tracking SDKs.

## Non-goals for now
Payments, accounts, iOS, AR live preview, LiDAR/ARCore pose capture, social features.
