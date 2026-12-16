# Play Store readiness

Checked 2026-12-16 against Google's own pages unless marked otherwise. "Status" is about this repo.
If a row says unverified, I could not confirm it from an official page.

| Area | What Google requires (source) | Status here |
|---|---|---|
| Target API | New apps and updates must target Android 16 (API 36) by 2026-08-31 (extension to 2026-11-01 was available); existing apps must target 35+ ([Play help: target API](https://support.google.com/googleplay/android-developer/answer/11926878)). That date has passed. | OK. Flutter 3.50.1's default `targetSdkVersion` is 36 (read from the SDK's `FlutterExtension.kt`). Next target bump is expected around Aug 2027: unverified, check then. |
| 16 KB page size | Apps targeting 35+ must support 16 KB pages on 64-bit devices; from 2027-02-01 updates that do not are blocked. Pure Java/Kotlin apps already comply; native libs need AGP 8.5.1+ and NDK r28+ or aligned prebuilts ([Android docs](https://developer.android.com/guide/practices/page-sizes)). | Partly verified 2026-12-16 on the **debug** APK: `zipalign -c -P 16 -v 4` passes and every arm64 `.so` has LOAD alignment >= 0x4000 (libflutter.so, libdartjni.so, camera/image-processing libs). Not verified: the **release** APK (`libapp.so` AOT) and running on a 16 KB device/emulator image. A local release build fails in the nix shell (JDK 17 crashes Android lint, `List.removeLast`); CI uses JDK 21. Backlog B-08. |
| Closed testing for new personal accounts | Personal accounts created after 2023-11-13 need a closed test with 12+ testers opted in continuously for 14 days before applying for production access ([Play help](https://support.google.com/googleplay/android-developer/answer/14151465)). The page mentions no other exemption; third-party blogs say organisation accounts are exempt, unverified. | Decided: personal. See launch plan below. |
| Developer account (decided: personal) | Personal accounts must verify access to an Android device with the Play Console mobile app; organisation accounts need a D-U-N-S number which can take up to 30 days ([Play help](https://support.google.com/googleplay/android-developer/answer/13628312)). Fee: older guidance says one-time US$25, current fee unverified. | Decided: personal, so the closed test applies. |
| Android developer verification | Google is rolling out developer verification; protections start 2026-09-30 in Brazil, Indonesia, Singapore, Thailand on certified devices, global in 2027; Play-verified developers get apps auto-registered; sideloading stays possible ([Android Developers Blog](https://android-developers.googleblog.com/2026/03/android-developer-verification-rolling-out-to-all-developers.html)). | Affects the GitHub APK channel: register the package name once the account exists. Details of the registration flow unverified. |
| Data safety form | Required for every app on closed, open or production tracks (not internal-only). Privacy policy link required even when nothing is collected. Data sent off device by the app counts as "collected". Form asks if data is encrypted in transit and whether users can request deletion ([Play help](https://support.google.com/googleplay/android-developer/answer/10787469)). | Photos (and their camera heading and timestamps) are uploaded to our server, so "Photos" and "Other user content" are collected. Without TLS we cannot truthfully say "encrypted in transit". Blocks on B-10. Location no longer collected (B-07). |
| Privacy policy | Needs a public URL ([same page](https://support.google.com/googleplay/android-developer/answer/10787469)). Camera is a sensitive permission; consent and secure handling expected (User Data policy, as summarised in my search, official page not opened in full). | Draft written (PRIVACY_POLICY.md) with fake placeholders, and summarised in-app. Needs hosting: B-09 (domain later). |
| Location | Fine location is a "precise location" data type; apps targeting Android 17 (API 37+) from 2027-01-27 need a Play Console declaration for fine location (search summary of Play policy; page not opened). | Moot: location permission removed. |
| Store listing | Icon 512x512 32-bit PNG, max 1024 KB; feature graphic 1024x500 JPEG/24-bit PNG no alpha; 2 to 8 phone screenshots, 320 to 3840 px per side, 9:16 or 16:9; short description 80 characters ([Play help](https://support.google.com/googleplay/android-developer/answer/9866151)). Title/full description limits not on that page, unverified. | Icon: built in B-01 (512 px file in `app/assets/store/`). Screenshots, feature graphic, copy: B-16. |
| Content rating, target audience, ads declaration, app access | Declared in Play Console "App content" before release (standard Console steps; not individually re-checked today). | Needs user at submission time. App has no ads, no login, no UGC. |
| AI-generated content policy | Applies to apps that generate content with generative AI ([Play help](https://support.google.com/googleplay/android-developer/answer/14094294)). | Photogrammetry is not generative AI. Not applicable as far as I can tell; confirm in the Console questionnaire. |
| Permissions used | CAMERA, INTERNET, POST_NOTIFICATIONS (location removed; notifications are optional and asked in context). Camera declared `required=false` so non-camera devices are not excluded, but the app is useless there. | Fine. Sensors need no permission. |
| Signing | Play App Signing + upload key (general Play practice, not re-checked today). Release APK/AAB already signed with a permanent key in GitHub secrets. | Decided: later; the existing key stays the upload key. |
| ApplicationId / brand | Cannot change after first upload. | Done: **Meshwalk**, `app.meshwalk.android` (DECISIONS.md). Trademark search still to do. |
| Cleartext HTTP | Not a Play rejection reason by itself, but undermines the Data safety answer and user trust. | Remove for the store build once a TLS backend exists (B-10). |

## Must replace before publishing (placeholders)
- `Example Operator` (operator name) and `privacy@example.invalid` (contact) in PRIVACY_POLICY.md and, if repeated, STORE_LISTING.md.
- `[date]` effective date, the hosted-server retention `[N] days`, and the `https://example.invalid/privacy` URL.
- Support email in the Play listing.

## Crash reporting
Play Console Android vitals only, no SDK (DECISIONS.md). Revisit with the hosted backend.

## Launch plan and realistic timeline (personal account)
| Week | Step |
|---|---|
| 0 | Create the personal developer account (identity verification, Android-device check with the Play Console app). Register the package `app.meshwalk.android` for developer verification. |
| 0 to 1 | Needs a backend people can actually reach (B-10) or an honest "bring your own server" build. Publish the privacy policy URL, fill Data safety and App content, upload the first AAB to **internal** testing (exempt from Data safety). |
| 1 | Recruit 15 to 20 testers (not 12: drop-outs reset their 14-day clock). Start the **closed test**. |
| 1 to 3 | Closed test runs: 14 continuous days, at least 12 testers opted in. Ship fixes as new closed-test builds, collect feedback. |
| 3 | Apply for production access in the Console (it asks about the test and readiness). Google reviews it: duration unverified, plan for several days. |
| 3 to 4 | Staged production rollout, e.g. 10 %, then 100 %. |
Total: roughly 4 weeks from account creation if nothing is rejected, plus however long B-10 takes. Third-party blogs report rejected production applications restarting the test; unverified.

## Release checklist (order)
1. Decide brand and applicationId; create Play developer account; start the closed test clock early.
2. Host privacy policy; fill Data safety and App content.
3. TLS backend (or ship a "bring your own server" build with honest wording).
4. 16 KB check, real-phone sweep (B-08).
5. Listing assets (B-16), 12+ testers for 14 days, apply for production.
