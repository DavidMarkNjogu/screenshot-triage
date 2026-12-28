# Start here

Updated 28 Dec 2026. Works with any AI tool. Do one task at a time.

**What it is:** an Android app that reads the Screenshots folder, sorts it, shows opportunities by deadline, clears clutter, and copies the good ones to the laptop. Flutter. Text is read on the phone.

| File | Job |
|---|---|
| `app/lib/logic.dart` | The rules: sorting, deadlines, private text, warnings. No screens |
| `app/lib/cleanup.dart` | What may be offered to the bin, and learning from taps |
| `app/lib/laptop.dart` | Talks to the laptop program |
| `app/lib/pages.dart` | The Clean up and Laptop screens |
| `app/lib/main.dart` | The database (`Ledger`), the scan, and the other screens |
| `desktop/server.mjs` | The laptop program. Node, no packages |
| `tools/phone_test.py` | Uses the app on an emulated phone and saves pictures |
| `app/test/` | Tests. `shared-cases.json` is shared with the private project `social-link-aggregator` |
| `tools/patch_android.py` | Permissions and signing. GitHub creates the rest of the Android project |
| `viewer/index.html` | The laptop report page |

## Rules that must not change

1. **`main` is live.** A push to `main` builds and publishes an update that the phone offers. Work on a branch. Marcus says when to merge.
2. Text recognised as private is never saved, copied or synced. The rules miss some wordings: add each miss to `shared-cases.json`. Images go only to the owner's own laptop, and never private ones.
3. Pictures go to Android's bin, never deleted for good. The owner picks, and Android confirms. Before each move the app checks that the picture has not changed, and that the copy which stays is still there. When unsure, leave the picture alone.
4. Never call an opportunity safe. Show the warning signs only.
5. This repo is public: no private notes, real screenshots or keys. Test examples are invented.
6. A rule change goes into `logic.dart`, into `src/text.mjs` of the other project, and into both copies of `shared-cases.json`.

## Checks

Flutter is not on this laptop. GitHub runs the checks on every branch (`.github/workflows/check.yml`).

```powershell
git push
```

```powershell
gh run list -R DavidMarkNjogu/screenshot-triage -L 1
```

Expected: `completed  success`. Three jobs run: `check` (code and tests), `build` (makes the APK) and `phone` (uses the app on an emulated phone). See the pictures with:

```powershell
gh run download -R DavidMarkNjogu/screenshot-triage -n phone-pictures -D phone-pictures
```

## Next, in order

1. **Marcus:** say yes to merging `feat/privacy-and-dates`. On the phone: update, look through **Search all > private** for mistakes, then try **Clean up > Exact copies** with a few pictures and take them back out of the bin.
2. Scanning at night while charging. Today it scans when the app is opened.
3. Accepting links and images from the Android share sheet.
4. Marking pictures with large faces as private. Many posters have faces, so test it on real posters first.
5. Todoist tasks from deadlines. Needs Marcus's own token, typed on the phone.

Left out on purpose: sending text to a cloud AI (the learning works offline), and changing things from the laptop.

## Easy mistakes

- Pushing to `main` to "test" it. That ships it.
- Resolving "closes Friday" from today. It counts from the day of the screenshot.
- Reading `5/1/2027` as 1 May. Kenya writes the day first.

## Decisions (28 Dec 2026)

- A chat screenshot is private only when it has no opportunity words, because many opportunities arrive in chats.
- The first start after the update also cleans old rows. Report entries stay on the phone without their raw text, and are no longer synced. Items marked Keep by hand are left alone, but private-looking ones are no longer copied.
- "closes next Friday" gives no date, because people mean different Fridays by it.
- Copying to the laptop goes over Wi-Fi with the laptop's own certificate, remembered at the first connection. No cloud, no cost, no account.
- Only screenshots marked Keep are copied. The laptop drive is small.
- Kept pictures with no readable text are not copied, because the app cannot tell whether they are private.
- `catalog.json` uses the content hash as the key and lists the places of each copy, as the file ledger's PRD asks.
