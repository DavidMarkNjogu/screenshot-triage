# Start here

Updated 28 Dec 2026. Works with any AI tool. Do one task at a time.

**What it is:** an Android app that reads the Screenshots folder, sorts it, and shows opportunities by deadline. Flutter. Text is read on the phone.

| File | Job |
|---|---|
| `app/lib/logic.dart` | The rules: sorting, deadlines, private text, warnings. No screens |
| `app/lib/main.dart` | The database (`Ledger`), the scan, and every screen |
| `app/test/` | Tests. `shared-cases.json` is shared with the private project `social-link-aggregator` |
| `tools/patch_android.py` | Permissions and signing. GitHub creates the rest of the Android project |
| `viewer/index.html` | The laptop report page |

## Rules that must not change

1. **`main` is live.** A push to `main` builds and publishes an update that the phone offers. Work on a branch. Marcus says when to merge.
2. Text recognised as private is never saved, copied or synced. The rules miss some wordings: add each miss to `shared-cases.json`. Images never leave the phone.
3. Nothing deletes a screenshot. Toss only hides.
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

Expected: `completed  success`. It analyses the code and runs the tests. It does not open the app, so the screens need a real phone.

## Next, in order

1. **Marcus:** say yes to merging `feat/privacy-and-dates`. Then on the phone: update, open the app, check that "Private, text not kept" shows a number, and look through **Search all > private** for mistakes.
2. Import `inbox.json` from `social-link-aggregator`, so saved Reels appear in Closing soon.
3. Accept links and images from the Android share sheet.
4. Learn from Keep and Toss taps (FRD, FR-E6).

## Easy mistakes

- Pushing to `main` to "test" it. That ships it.
- Resolving "closes Friday" from today. It counts from the day of the screenshot.
- Reading `5/1/2027` as 1 May. Kenya writes the day first.

## Decisions (28 Dec 2026)

- A chat screenshot is private only when it has no opportunity words, because many opportunities arrive in chats.
- The first start after the update also cleans old rows. Report entries stay on the phone without their raw text, and are no longer synced. Items marked Keep by hand are left alone, but private-looking ones are no longer copied.
- "closes next Friday" gives no date, because people mean different Fridays by it.
