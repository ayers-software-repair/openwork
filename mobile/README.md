# Howland Mobile (Capacitor)

On iPhone this is a paired companion to Howland on your own computer. It shows the desktop's
shared workspace: shared chats, the local model on the computer and the archives its owner allows.
It is built with [Capacitor](https://capacitorjs.com/). This directory is a **standalone npm
project** at the repo root on purpose: the pnpm workspace globs `apps/*` and `packages/*`, so
placing it under `apps/` would pull Capacitor into the workspace lockfile. Install its deps with
`npm install` from inside `mobile/`, not pnpm.

## The iPhone app

- `howland.ref` names the exact Howland commit the workspace comes from. That commit pins the
  Platform release. `.github/actions/stage-phone` brings both in at build time; neither is copied here.
- `howland-pair/` is the connection. It reads the setup code with the camera, connects over
  TLS 1.3 to that one private address, checks the certificate's fingerprint before it sends
  anything, and keeps the connection in the phone's Keychain. The web page opens no address itself.
- `howland-look/` is Look on this phone. See below.
- `prepare-ios.py` finishes the generated project: brand pictures, camera, photo and local network
  wording, and the `howland:` link.
- `phone-check.yml` proves all of that on Linux, then compiles the app on a Mac without signing it.
  `ios-submission.yml` compiles and signs on a Mac and records exactly what it built. It uploads
  nothing to Apple.

### Look on this phone

The person adds photos and folders, asks in plain words, and sees the matching photo or page with a
short answer. All of it happens on the phone. It works without a paired computer and never uses one.

- **Only what is added.** Photos go through the system's own full or limited choice, folders through
  the system picker and its saved permission. The plugin has no call that changes, deletes or sends.
- **The index** holds the words found, never a copy of a photo or file. It is one SQLite file in the
  app's private storage, readable only while the phone is unlocked and left out of backups. One
  button deletes it together with the list of places.
- **What is read:** photos and pictures with Apple's Vision (words and what is shown), PDF pages with
  PDFKit (a page without words is read as a picture), Word `.docx`, RTF, and any plain text such as
  notes, CSV, Markdown, JSON or source code. Not Excel `.xlsx`, Pages, older Word, web pages, mail or
  video.
- **Word files** are read by `WordText.swift`: text only, unpacked in memory. It opens no macro, link,
  picture or file inside the file, and refuses one that is damaged, over 50 MB, or over 20 MB of text
  parts once unpacked.
- **Limits:** the first 400 pages of a PDF, 30 scanned pages in one PDF, the first 2 MB of text in a
  file, no other file over 300 MB. Items in iCloud that are not on the phone are counted, never
  downloaded. When the phone holds a small copy of such a photo, that is read and marked instead.
- **Reading** goes one photo, file or page at a time while the screen is open, and stops with it.
- **The answer:** the index is searched first. `PhoneEngine` is one small interface; the phone is asked
  each time whether an engine is available, and its model name is never used. Only Apple's on-device
  model is there today. It gets the best few passages as text, has no tools, and its answer is shown
  only if it names a passage and holds no number that is not in them. Without a model the search
  results are shown, and the screen says why. A downloaded model would join `PhoneEngines`.

The iPhone app has not yet been tried on a device. Android still wraps the older web UI below and
has no pairing.

## What is here

- `capacitor.config.ts` — appId `repair.ayers.howland`, appName `Howland`, `webDir: dist`, and a
  `server` block that lets the app reach a user-set Howland server (see below).
- `package.json` — `@capacitor/core` + `@capacitor/cli` + `@capacitor/ios` + `@capacitor/android`.
- `.gitignore` — ignores the generated `android/`/`ios/` projects, `node_modules/`, the
  staged `dist/`, and build outputs.

The native platform projects are intentionally absent. The release workflow generates them
in CI; to work locally, generate them yourself (next section).

## First-time local setup (needs a real device/build environment)

```sh
cd mobile
npm install

# Build the web bundle and stage it where capacitor.config.ts expects it (webDir: dist).
# From the repo root:
#   pnpm --filter @openwork/app run build:web
#   rm -rf mobile/dist && mkdir -p mobile/dist && cp -R apps/app/dist/. mobile/dist/

# Generate the native projects (requires Xcode for iOS, Android SDK for Android):
npx cap add ios
npx cap add android

# Copy web assets + sync native deps:
npx cap sync

# Open in the native IDEs:
npx cap open ios       # Xcode
npx cap open android   # Android Studio
```

The generated `android/` and `ios/` folders stay UNcommitted by design (see .gitignore);
the workflow stamps versioning/identity after generation and package-lock.json pins the
inputs. (The old guidance said to commit them — superseded 2026-08-24.) Ignore: (remove them from
`.gitignore`) so you control signing, versioning, icons, and native config, then update the
release workflow's "add platform" step (it only runs `cap add` when the folder is missing).

## Pointing the app at a Howland server

Howland is self-hosted, so the mobile app must reach a user-provided server. Two build-time
env vars in `capacitor.config.ts` control this:

- `HOWLAND_SERVER_URL` — if set, the webview loads that live server directly
  (Capacitor `server.url`) instead of the bundled UI. Leave unset to ship the bundled UI.
- `HOWLAND_ALLOWED_HOSTS` — comma-separated hosts the in-app webview may navigate to
  (Capacitor `allowNavigation`), so API/websocket calls to the user's server are allowed.

## Release workflow and signing

Android builds in **`.github/workflows/release.yml`** (the one desktop+mobile release; the
separate mobile workflow is folded in). The `build-android` leg uploads the signed
`Howland-Client-Android.aab` (Google Play) and `.apk` (Amazon Appstore) as the `store-android`
Actions artifact; neither ever reaches the release page, because phones install from stores only
(owner, D1625). When `vars.PLAY_SUBMISSION_ENABLED` is `true` the leg also uploads the AAB to
Play's internal track through the platform kit's `play-upload` action; the APK stays a hand upload
to Amazon. Without its signing secrets the leg builds only the
debug-signed `unsigned-android` twin for testing.

iOS builds in **`.github/workflows/ios-submission.yml`** — its own dispatch, out of the
release chain. It HARD FAILS without signing secrets, and its `.ipa` is a 90-day CI artifact
on the run page (never a release asset; App Store Connect is the channel). Dispatched with
`submit`, it also validates and uploads the `.ipa` through the platform kit's `app-store-upload`
action; that refuses to start unless `vars.APPLE_SUBMISSION_ENABLED` is `true`. The export
`method` defaults to `app-store`; change it (with a matching provisioning profile) to
`ad-hoc` or `development` for direct device sideloading.

Secrets, named exactly as the workflows read them:

Android: `ANDROID_KEYSTORE_BASE64` (base64 of the upload keystore), `ANDROID_KEY_ALIAS`,
`ANDROID_KEY_PASSWORD`, `ANDROID_STORE_PASSWORD`.

iOS: `APPLE_CERT_P12_BASE64`, `APPLE_CERT_PASSWORD`, `APPLE_TEAM_ID`,
`APPLE_PROVISIONING_PROFILE_BASE64` (bundle id `repair.ayers.howland`; the profile NAME is derived
from the file — no separate name secret). Submission adds `APP_STORE_CONNECT_KEY_P8` (the `.p8`
text), `APP_STORE_CONNECT_KEY_ID` and `APP_STORE_CONNECT_ISSUER_ID`.

Play upload: variables `PLAY_SUBMISSION_ENABLED`, `GCP_WORKLOAD_IDENTITY_PROVIDER` and
`GCP_PLAY_SERVICE_ACCOUNT` (keyless, over OIDC). Both uploads also need `PLATFORM_READ_KEY` to
check the kit out.

Publishing (shared with the desktop legs): `RELEASES_PAT`, `contents:write` on
`ayers-software-repair/howland-releases`.
