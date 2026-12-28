# Screenshot Triage

**[Download the latest app (APK)](https://github.com/DavidMarkNjogu/screenshot-triage/releases/latest/download/app-release.apk)**

Tap the link on your phone, then tap Install when Android asks. Later updates: tap Update in the app, which downloads the new APK in your browser.

On-device Android app that scans only the Screenshots folder, keeps a persistent ledger of what it has seen, removes duplicates and sorts the rest into Keep / Maybe / Toss with free on-device OCR and keyword rules. No AI tokens are used.

Builds are made by GitHub Actions on every push to `main`.

## Web report

`viewer/index.html` is a static page that shows the synced report on a laptop. Open it, paste the web sync key from the app, and the report loads. Only titles, deadlines, links and actions of items in the report are synced. Screenshots and OCR text of other items never leave the phone.

## Private screenshots

Payment messages, login codes, ID and card numbers, passwords and personal chats are recognised on the phone and marked Private. Once recognised, their text is not saved, copied or synced. The rules miss some, so always look at a batch before you paste it anywhere. If one is marked by mistake, open it from **Search all > private**, tap **Not private**, then scan again with **All** and **Any date**.

## For developers

Rules live in `app/lib/logic.dart`, screens in `app/lib/main.dart`. Start with [docs/handoff/START-HERE.md](docs/handoff/START-HERE.md).
