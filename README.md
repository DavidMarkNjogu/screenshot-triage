# Screenshot Triage - Day 1 (scan core)

Setup (once, on your laptop with Flutter installed):

1. `flutter create --platforms android screenshot_triage`
2. Replace `pubspec.yaml` and `lib/main.dart` in that project with the two files from this zip.
3. In `android/app/src/main/AndroidManifest.xml`, add inside `<manifest>` (above `<application>`):

```xml
<uses-permission android:name="android.permission.READ_MEDIA_IMAGES"/>
<uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>
```

4. `flutter pub get`, then plug in the phone (USB debugging on) and `flutter run`.

Tap "Scan screenshots" and allow photo access. You get counts: scanned, exact duplicates, near duplicates, unique.

Notes:
- Nothing is deleted or moved. Day 1 only counts.
- Near-duplicate check can over-match text-heavy screenshots with similar layouts. Treat that number as a guess until Day 2 adds the OCR text check.
- Progress is not saved yet (Day 2 adds saved progress).
