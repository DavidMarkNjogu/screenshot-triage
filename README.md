# Screenshot Triage

**[Download the latest app (APK)](https://github.com/DavidMarkNjogu/screenshot-triage/releases/latest/download/app-release.apk)**

Tap the link on your phone, then tap Install when Android asks. Later updates: tap Update in the app, which downloads the new APK in your browser.

On-device Android app that scans only the Screenshots folder, keeps a persistent ledger of what it has seen, removes duplicates and sorts the rest into Keep / Maybe / Toss with free on-device OCR and keyword rules. No AI tokens are used.

Builds are made by GitHub Actions on every push to `main`.

## Web report

`viewer/index.html` is a static page that shows the synced report on a laptop. Open it, paste the web sync key from the app, and the report loads. Only titles, deadlines, links and actions of items in the report are synced. Screenshots and OCR text of other items never leave the phone.
