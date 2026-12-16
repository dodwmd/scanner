# Privacy policy (DRAFT, not yet published)

Placeholders in [brackets] need the owner's details. Have it reviewed before publishing; this is not legal advice.

Effective: [date]. App: Meshwalk. Operator: Example Operator (placeholder). Contact: privacy@example.invalid (placeholder).

## What Meshwalk does
Meshwalk takes photos with your camera so a server can build a 3D model of what you photographed.

## What stays on your phone
Your scans (photos and a small file of notes about each photo: time, compass direction, a sharpness score,
image size) are stored in the app's private storage. Nothing leaves your phone until you choose to upload.
Deleting a scan in the app removes it from the phone.

## What is sent when you upload or check coverage
The photos of that scan and the notes above are sent to the reconstruction server you set in the app
[hosted version: operated by Example Operator at example.invalid]. The server builds the 3D model and returns it to you.
The app does not send your location; it does not ask for location access.
Models and photos stay on the server until you delete the job in the app [hosted version: or until [N] days].
A "coverage check" job is deleted from the server automatically when the check ends.

## Permissions
Camera: to take the photos. Internet: to talk to the server. Notifications (optional): to tell you when a 3D model is ready; the app then checks the server in the background every 15 minutes or so while it is waiting for a model. The app also reads the phone's motion and compass
sensors to help you capture steadily; that data is not sent anywhere except as the per-photo compass direction.

## What we do not do
No ads, no tracking, no analytics SDKs, no selling or sharing data. Crash statistics, if you share them in Android settings, are collected by Google Play (Android vitals), not by us.

## Your choices
Delete any scan from the app. To delete data on the server, delete the job in the app's server screen
[or email privacy@example.invalid]. Revoke the camera permission in Android settings at any time.

## Security
Uploads use HTTPS [hosted version]. If you point the app at a server over plain HTTP, your photos and access
token are not encrypted on the way; the app only allows this for self-hosted use.

## Children
Meshwalk is not directed at children.

## Changes
We will update this page and the date above.
