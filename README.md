# Screenshot Triage

On-device Android app that scans only the Screenshots folder, keeps a persistent ledger of what it has seen, removes duplicates and sorts the rest into Keep / Maybe / Toss with free on-device OCR and keyword rules. No AI tokens are used.

Install: open the latest build under Releases and install `app-release.apk`. The build is made by GitHub Actions on every push to `main`.

## Web report

`viewer/index.html` is a static page that shows the synced report on a laptop. Open it, paste the web sync key from the app, and the report loads. Only titles, deadlines, links and actions of items in the report are synced. Screenshots and OCR text of other items never leave the phone.
