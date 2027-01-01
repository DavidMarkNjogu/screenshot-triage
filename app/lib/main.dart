import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:photo_manager/photo_manager.dart';
import 'package:sqflite/sqflite.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'cleanup.dart';
import 'laptop.dart';
import 'logic.dart';
import 'pages.dart';
import 'fun.dart';
import 'search.dart';

const kBuild = int.fromEnvironment('BUILD');

@pragma('vm:entry-point')
void startCallback() => FlutterForegroundTask.setTaskHandler(_KeepAlive());

class _KeepAlive extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}
  @override
  void onRepeatEvent(DateTime timestamp) {}
  @override
  Future<void> onDestroy(DateTime timestamp) async {}
}

const kBg = Color(0xFF0E1012);
const kCard = Color(0xFF1A1E22);
const kGreen = Color(0xFFB8F35A);
const kRed = Color(0xFFFF6B5E);
ButtonStyle _solid(Color c) => FilledButton.styleFrom(backgroundColor: c, foregroundColor: kBg);

final _thumbs = <String, Future<Uint8List?>>{};
Future<Uint8List?> thumb(String id, [int w = 700, int h = 1200]) {
  if (_thumbs.length > 150) _thumbs.clear();
  return _thumbs['$id/$w'] ??= AssetEntity.fromId(id).then((a) async => a?.thumbnailDataWithSize(ThumbnailSize(w, h)));
}

Widget shot(String id, {BoxFit fit = BoxFit.contain, int w = 700, int h = 1200}) => FutureBuilder<Uint8List?>(
      key: ValueKey('$id/$w'),
      future: thumb(id, w, h),
      builder: (_, s) => s.data != null
          ? Image.memory(s.data!, fit: fit, gaplessPlayback: true)
          : Center(child: s.connectionState == ConnectionState.done ? const Icon(Icons.broken_image_outlined) : const CircularProgressIndicator()),
    );

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    final base = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(seedColor: kGreen, brightness: Brightness.dark).copyWith(primary: kGreen, onPrimary: kBg, surface: kBg),
      scaffoldBackgroundColor: kBg,
      cardTheme: const CardThemeData(color: kCard),
    );
    return MaterialApp(
      title: 'Screenshot Triage',
      debugShowCheckedModeBanner: false,
      theme: base.copyWith(textTheme: GoogleFonts.dmSansTextTheme(base.textTheme)),
      home: const Home(),
    );
  }
}

Set<String> _tokens(String t) =>
    t.toLowerCase().split(RegExp(r'[^a-z0-9]+')).where((w) => w.length > 2).toSet();

double _jaccard(Set<String> a, Set<String> b) {
  if (a.isEmpty && b.isEmpty) return 1;
  final i = a.intersection(b).length;
  return i / (a.length + b.length - i);
}

int _hamming(int a, int b) {
  var v = a ^ b, c = 0;
  while (v != 0) {
    v &= v - 1;
    c++;
  }
  return c;
}

int _dhash(img.Image src) {
  final g = img.grayscale(img.copyResize(src, width: 9, height: 8, interpolation: img.Interpolation.average));
  var h = 0;
  for (var y = 0; y < 8; y++) {
    for (var x = 0; x < 8; x++) {
      h = (h << 1) | (g.getPixel(x, y).r > g.getPixel(x + 1, y).r ? 1 : 0);
    }
  }
  return h;
}

// ---------- Ledger (persists between scans and days) ----------
class Ledger {
  late Database db;
  Future<void> open() async {
    db = await openDatabase(
      '${await getDatabasesPath()}/ledger.db',
      version: 5,
      onCreate: (d, _) async {
        await d.execute('CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT)');
        await d.execute(
          'CREATE TABLE shots(id TEXT PRIMARY KEY, created INT, size INT, sha TEXT, dh INT, text TEXT, bucket TEXT, score INT, reason TEXT, dup_of TEXT, status TEXT, batch INT, title TEXT, deadline TEXT, link TEXT, action TEXT, gone INT)');
      },
      onUpgrade: (d, o, n) async {
        if (o < 4) {
          await d.execute('CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT)');
        }
        if (o < 3) {
          await d.execute("DELETE FROM shots WHERE bucket='toss' AND (text IS NULL OR text='')");
        }
        if (o < 2) {
          for (final c in ['batch INT', 'title TEXT', 'deadline TEXT', 'link TEXT', 'action TEXT']) {
            await d.execute('ALTER TABLE shots ADD COLUMN $c');
          }
        }
        if (o < 5) await d.execute('ALTER TABLE shots ADD COLUMN gone INT'); // when its picture went to the bin
      },
    );
    await db.execute('CREATE TABLE IF NOT EXISTS marks(id TEXT PRIMARY KEY, mark TEXT)');
    await db.execute('CREATE TABLE IF NOT EXISTS links(url TEXT PRIMARY KEY, title TEXT, due TEXT, comment TEXT, warnings TEXT)');
    await db.execute('CREATE TABLE IF NOT EXISTS copied(sha TEXT PRIMARY KEY)');
    await _forgetPrivate();
  }

  // Runs once, for rows saved before the privacy filter existed. Report entries stay on this phone, without the
  // raw text, and are no longer synced: their title or link may be private too.
  // Items you marked Keep yourself are left alone, but exportBatch never copies them if they look private.
  Future<void> _forgetPrivate() async {
    if ((await db.query('meta', where: "k='private_sweep'")).isNotEmpty) return;
    final rows = await db.query('shots', columns: ['id', 'text', 'status'], where: "text != '' AND NOT (status='reviewed' AND bucket='keep')");
    final b = db.batch();
    for (final r in rows) {
      final why = privateReason(r['text'] as String);
      if (why == null) continue;
      final change = r['status'] == 'done' ? {'bucket': 'private', 'reason': why, 'text': ''} : {'bucket': 'private', 'reason': why, 'text': '', 'dh': null, 'dup_of': null, 'status': 'auto'};
      b.update('shots', change, where: 'id=?', whereArgs: [r['id']]);
    }
    b.insert('meta', {'k': 'private_sweep', 'v': '1'});
    await b.commit(noResult: true);
  }

  Future<List<Map<String, Object?>>> forSync() => q("status='done' AND bucket != 'private'");

  // You said this one is not private: forget it, and let the next scan read it in full.
  // A report entry is kept, because Claude's title and deadline cannot be read again.
  Future<void> notPrivate(String id) => db.transaction((t) async {
        await t.insert('meta', {'k': 'public:$id', 'v': '1'}, conflictAlgorithm: ConflictAlgorithm.replace);
        await t.update('shots', {'bucket': 'keep', 'reason': 'signals'}, where: "id=? AND status='done'", whereArgs: [id]);
        await t.delete('shots', where: "id=? AND status!='done'", whereArgs: [id]);
      });

  Future<Set<String>> publicIds() async =>
      {for (final r in await db.query('meta', where: "k LIKE 'public:%'")) (r['k'] as String).substring(7)};

  Future<Map<String, String>> marks() async => {for (final m in await db.query('marks')) m['id'] as String: m['mark'] as String};

  Future<Set<String>> copied() async => {for (final r in await db.query('copied')) r['sha'] as String};
  Future<void> setCopied(Set<String> shas) => db.transaction((t) async {
        await t.delete('copied');
        final b = t.batch();
        for (final s in shas) {
          b.insert('copied', {'sha': s});
        }
        await b.commit(noResult: true);
      });

  /// The picture is in the phone's bin, or back from it. What was read from it stays searchable.
  Future<void> setGone(List<String> ids, bool gone) async {
    final b = db.batch();
    for (final id in ids) {
      b.update('shots', {'gone': gone ? DateTime.now().millisecondsSinceEpoch ~/ 1000 : null}, where: 'id=?', whereArgs: [id]);
    }
    await b.commit(noResult: true);
  }

  Future<Laptop?> laptop() async {
    final r = await db.query('meta', where: "k='laptop'");
    if (r.isEmpty) return null;
    final j = jsonDecode(r.first['v'] as String) as Map<String, dynamic>;
    return Laptop(j['address'] as String, j['fingerprint'] as String, j['token'] as String);
  }

  Future<void> setLaptop(Laptop? l) async {
    if (l == null) {
      await db.delete('meta', where: "k='laptop'");
      await db.delete('copied');
      return;
    }
    await db.insert('meta', {'k': 'laptop', 'v': jsonEncode({'address': l.address, 'fingerprint': l.fingerprint, 'token': l.token})}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Taste> taste() async => Taste(await db.query('shots', columns: ['text', 'bucket'], where: "status IN ('reviewed','done')"));

  /// Sorts the waiting Maybes again with what your latest taps teach.
  Future<int> resort() async {
    final t = await taste();
    if (!t.ready) return 0;
    var n = 0;
    final b = db.batch();
    for (final r in await db.query('shots', columns: ['id', 'text', 'reason'], where: "bucket='maybe' AND status='auto' AND gone IS NULL")) {
      if ('${r['reason']}'.contains('error')) continue;
      final j = t.judge(r['text'] as String);
      if (j.bucket == 'maybe') continue;
      n++;
      b.update('shots', {'bucket': j.bucket, 'reason': j.reason}, where: 'id=?', whereArgs: [r['id']]);
    }
    await b.commit(noResult: true);
    return n;
  }

  Future<Map<String, int>> counts() async {
    final r = await db.rawQuery('SELECT bucket, COUNT(*) c FROM shots WHERE gone IS NULL GROUP BY bucket');
    return {for (final x in r) x['bucket'] as String: x['c'] as int};
  }

  Future<List<Map<String, Object?>>> q(String where, {String? order, int? limit}) =>
      db.query('shots', where: where, orderBy: order, limit: limit);

  Future<int> n(String where) async =>
      Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM shots WHERE $where')) ?? 0;

  Future<void> setBucket(String id, String b) =>
      db.update('shots', {'bucket': b, 'status': 'reviewed'}, where: 'id=?', whereArgs: [id]);

  Future<void> restore(String id, Object? bucket, Object? status) =>
      db.update('shots', {'bucket': bucket, 'status': status}, where: 'id=?', whereArgs: [id]);

  Future<void> archive(List<String> ids, {bool undo = false}) async {
    final b = db.batch();
    for (final id in ids) {
      b.update('shots', {'bucket': undo ? 'maybe' : 'toss', 'status': undo ? 'auto' : 'archived'}, where: 'id=?', whereArgs: [id]);
    }
    await b.commit(noResult: true);
  }

  static const _sendable = "bucket='keep' AND status IN ('auto','reviewed','sent')";

  // Builds the text-only batch for Claude. Unconfirmed (sent) items come first so nothing is lost.
  Future<(String, int, int)> exportBatch() async {
    final allowed = await publicIds();
    final rows = (await q(_sendable, order: "CASE status WHEN 'sent' THEN 0 ELSE 1 END, created DESC"))
        .where((r) => allowed.contains(r['id']) || privateReason((r['text'] as String?) ?? '') == null)
        .take(20)
        .toList();
    if (rows.isEmpty) return ('', 0, 0);
    final batch = ((Sqflite.firstIntValue(await db.rawQuery('SELECT MAX(batch) FROM shots')) ?? 0)) + 1;
    final b = StringBuffer(
        'Triage these screenshots (OCR text only, no images). Reply ONLY with one line per item, exactly: ID | title | deadline as YYYY-MM-DD or - | link or - | next action. No other text.\n\n');
    for (final r in rows) {
      final t = ((r['text'] as String?) ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
      b.writeln('[${r['id']}] ${t.length > 350 ? t.substring(0, 350) : t}');
      await db.update('shots', {'status': 'sent', 'batch': batch}, where: 'id=?', whereArgs: [r['id']]);
    }
    return (b.toString(), rows.length, batch);
  }

  Future<int> importResults(String s) async {
    var n = 0;
    final dre = RegExp(r'^\d{4}-\d{2}-\d{2}$');
    for (final line in s.split('\n')) {
      final p = line.split('|').map((e) => e.trim()).toList();
      if (p.length < 5) continue;
      n += await db.update(
          'shots',
          {
            'status': 'done',
            'title': p[1],
            'deadline': dre.hasMatch(p[2]) ? p[2] : null,
            'link': p[3] == '-' ? null : p[3],
            'action': p.sublist(4).join(' | '),
          },
          where: 'id=?',
          whereArgs: [p[0].replaceAll(RegExp(r'[\[\]]'), '')]);
    }
    return n;
  }

  Future<String> syncKey() async {
    final r = await db.query('meta', where: "k='sync_key'");
    if (r.isNotEmpty) return r.first['v'] as String;
    final rnd = Random.secure();
    const cs = 'abcdefghijkmnpqrstuvwxyz23456789';
    final k = List.generate(24, (_) => cs[rnd.nextInt(cs.length)]).join();
    await db.insert('meta', {'k': 'sync_key', 'v': k});
    return k;
  }

  Future<int> resetAll() => db.delete('shots');

  Future<int> clearErrors() => db.delete('shots', where: "reason LIKE '%error%'");

  Future<int> total() async => Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM shots')) ?? 0;
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final ledger = Ledger();
  Map<String, int> c = {};
  int inLedger = 0, device = 0, processed = 0, sent = 0, done = 0;
  bool ready = false, scanning = false;
  int limit = 100;
  DateTime? since;
  List<String> why = [];
  String sample = 'none yet';
  final sw = Stopwatch();
  String? syncKey;
  String syncMsg = '';
  static const _sbUrl = 'https://lubphoqdqxzvvoeinqmq.supabase.co';
  static const _sbKey = 'sb_publishable_xgYfCxGTyzMH29A0mbMwtw_68spqdei';
  int? latestBuild;
  String? updateUrl;
  String? msg;
  int today = 0, streak = 0, xp = 0;
  List<Opp> soon = [];

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await ledger.open();
    syncKey = await ledger.syncKey();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'scan',
        channelName: 'Screenshot scan',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(eventAction: ForegroundTaskEventAction.nothing(), allowWakeLock: true),
    );
    await _refresh();
    setState(() => ready = true);
    _checkUpdate();
    // After the first scan, new screenshots are read whenever the app opens.
    if (inLedger > 0 && (await PhotoManager.getPermissionState(requestOption: const PermissionRequestOption())).hasAccess && mounted && !scanning) await _scan();
  }

  Future<void> _refresh() async {
    c = await ledger.counts();
    inLedger = await ledger.total();
    final w = await ledger.db.rawQuery("SELECT reason, COUNT(*) c FROM shots WHERE bucket IN ('toss','maybe') GROUP BY reason ORDER BY c DESC LIMIT 4");
    why = w.map((r) => '${r['reason']}: ${r['c']}').toList();
    final sm = await ledger.db.rawQuery("SELECT text FROM shots WHERE text != '' ORDER BY rowid DESC LIMIT 20");
    sample = 'none yet';
    for (final r in sm) {
      final raw = r['text'] as String;
      if (privateReason(raw) != null) continue;
      final t = raw.replaceAll(RegExp(r'\s+'), ' ');
      sample = t.length > 70 ? t.substring(0, 70) : t;
      break;
    }
    sent = await ledger.n("status='sent'");
    done = await ledger.n("status='done'");
    final days = {for (final m in await ledger.db.query('meta', where: "k LIKE 'cleared:%'")) (m['k'] as String).substring(8): int.tryParse('${m['v']}') ?? 0};
    String key(DateTime d) => d.toIso8601String().substring(0, 10);
    final now = DateTime.now();
    today = days[key(now)] ?? 0;
    xp = days.values.fold(0, (a, b) => a + b) * 10;
    streak = 0;
    for (var d = today > 0 ? now : DateTime(now.year, now.month, now.day - 1); (days[key(d)] ?? 0) > 0; d = DateTime(d.year, d.month, d.day - 1)) {
      streak++;
    }
    if (!scanning) {
      final t = DateUtils.dateOnly(now);
      soon = (await loadOpps(ledger)).where((o) => o.mark.isEmpty && o.due != null && !o.due!.isBefore(t)).toList()
        ..sort((a, b) => a.due!.compareTo(b.due!));
    }
    if (mounted) setState(() {});
  }

  Future<void> _scan() async {
    setState(() {
      scanning = true;
      msg = null;
      processed = 0;
    });
    final perm = await PhotoManager.requestPermissionExtend();
    if (!perm.hasAccess) {
      setState(() {
        scanning = false;
        msg = 'Allow photo access to scan your screenshots.';
      });
      return;
    }
    try {
      WakelockPlus.enable();
      await FlutterForegroundTask.requestNotificationPermission();
      await FlutterForegroundTask.startService(
        serviceId: 256,
        notificationTitle: 'Screenshot Triage',
        notificationText: 'Starting scan...',
        callback: startCallback,
      );
      sw
        ..reset()
        ..start();
      await _scanFolders();
    } catch (e) {
      msg = 'The scan stopped early: ${e.toString().split('\n').first}. Scan again to go on from the last save.';
    } finally {
      WakelockPlus.disable();
      FlutterForegroundTask.stopService();
      sw.stop();
      scanning = false; // before the refresh, so Closing soon reloads
      await _refresh();
      if (mounted) setState(() => scanning = false);
    }
  }

  Future<void> _scanFolders() async {
    final paths = await PhotoManager.getAssetPathList(
      type: RequestType.image,
      filterOption: FilterOptionGroup(orders: [OrderOption(type: OrderOptionType.createDate, asc: false)]),
    );
    final shots = paths.where((p) => p.name.toLowerCase().contains('screenshot')).toList();
    if (shots.isEmpty) {
      msg = 'No Screenshots folder found.';
      return;
    }
    var t = 0;
    for (final p in shots) {
      t += await p.assetCountAsync;
    }
    setState(() => device = t);

    final allowed = await ledger.publicIds();
    final known = (await ledger.db.query('shots', columns: ['id'])).map((r) => r['id'] as String).toSet();
    final shaSeen = {
      for (final r in await ledger.db.query('shots', columns: ['id', 'sha'], where: "bucket != 'dup' AND gone IS NULL")) r['sha'] as String: r['id'] as String
    };
    final kept = (await ledger.db.query('shots', columns: ['id', 'dh', 'text'], where: "bucket != 'dup' AND gone IS NULL"))
        .map((r) => (id: r['id'] as String, dh: r['dh'] as int?, tok: _tokens((r['text'] as String?) ?? ''), facts: facts((r['text'] as String?) ?? '')))
        .toList();
    final ocr = TextRecognizer();
    try {
      await _readShots(shots, allowed, known, shaSeen, kept, ocr);
    } finally {
      await ocr.close();
    }
  }

  Future<void> _readShots(List<AssetPathEntity> shots, Set<String> allowed, Set<String> known, Map<String, String> shaSeen,
      List<({String id, int? dh, Set<String> tok, String facts})> kept, TextRecognizer ocr) async {
    var batch = ledger.db.batch();
    final taste = await ledger.taste();
    final binned = {for (final r in await ledger.db.query('shots', columns: ['id'], where: 'gone IS NOT NULL')) r['id'] as String};

    outer:
    for (final p in shots) {
      final n = await p.assetCountAsync;
      for (var page = 0; page * 200 < n; page++) {
        for (final a in await p.getAssetListPaged(page: page, size: 200)) {
          if (since != null && a.createDateTime.isBefore(since!)) break outer;
          if (binned.contains(a.id)) await ledger.setGone([a.id], false); // you took it back out of the bin
          if (known.contains(a.id)) continue; // already tracked
          if (processed >= limit) break outer;
          processed++;
          final row = <String, Object?>{
            'id': a.id,
            'created': a.createDateSecond,
            'size': 0,
            'sha': '',
            'dh': null,
            'text': '',
            'bucket': 'toss',
            'score': 0,
            'reason': 'unreadable',
            'dup_of': null,
            'status': 'auto',
          };
          try {
            final bytes = await a.originBytes;
            if (bytes != null) {
              final sha = sha1.convert(bytes).toString();
              row['size'] = bytes.length;
              row['sha'] = sha;
              if (shaSeen.containsKey(sha)) {
                row
                  ..['bucket'] = 'dup'
                  ..['reason'] = 'exact'
                  ..['dup_of'] = shaSeen[sha];
              } else {
                final thumb = await a.thumbnailDataWithSize(const ThumbnailSize(64, 64));
                final im = thumb == null ? null : img.decodeImage(thumb);
                final dh = im == null ? null : _dhash(im);
                var text = '';
                String? ocrErr;
                File? tmp;
                try {
                  var f = await a.file;
                  if (f == null) {
                    tmp = File('${Directory.systemTemp.path}/st_${a.id}.jpg');
                    await tmp.writeAsBytes(bytes);
                    f = tmp;
                  }
                  text = (await ocr.processImage(InputImage.fromFile(f))).text;
                  if (text.trim().isEmpty) {
                    final big = await a.thumbnailDataWithSize(const ThumbnailSize(1080, 2400));
                    if (big != null) {
                      if (tmp != null && await tmp.exists()) await tmp.delete();
                      tmp = File('${Directory.systemTemp.path}/st_${a.id}_b.jpg');
                      await tmp.writeAsBytes(big);
                      text = (await ocr.processImage(InputImage.fromFile(tmp))).text;
                    }
                  }
                } catch (e) {
                  final m = 'ocr error: ${e.toString().split('\n').first}';
                  ocrErr = m.length > 240 ? m.substring(0, 240) : m;
                } finally {
                  if (tmp != null && await tmp.exists()) await tmp.delete();
                }
                final why = allowed.contains(a.id) ? null : privateReason(text);
                if (why != null) {
                  // Only the fact that it is private is kept. The words are dropped here.
                  row
                    ..['bucket'] = 'private'
                    ..['reason'] = why;
                  shaSeen[sha] = a.id;
                } else {
                  final tok = _tokens(text), fact = facts(text);
                  String? dupOf;
                  if (dh != null) {
                    for (final k in kept) {
                      if (k.dh != null && _hamming(k.dh!, dh) <= 4 && tok.isNotEmpty && _jaccard(k.tok, tok) >= 0.8 && k.facts == fact) {
                        dupOf = k.id;
                        break;
                      }
                    }
                  }
                  row
                    ..['dh'] = dh
                    ..['text'] = text;
                  if (dupOf != null) {
                    row
                      ..['bucket'] = 'dup'
                      ..['reason'] = 'near'
                      ..['dup_of'] = dupOf;
                  } else {
                    final r = taste.judge(text);
                    row
                      ..['bucket'] = ocrErr != null ? 'maybe' : r.bucket
                      ..['score'] = r.score
                      ..['reason'] = ocrErr ?? r.reason;
                    shaSeen[sha] = a.id;
                    kept.add((id: a.id, dh: dh, tok: tok, facts: fact));
                  }
                }
              }
            }
          } catch (e) {
            final m = 'error: ${e.toString().split('\n').first}';
            row['reason'] = m.length > 90 ? m.substring(0, 90) : m;
            row['bucket'] = 'maybe';
          }
          batch.insert('shots', row, conflictAlgorithm: ConflictAlgorithm.ignore);
          if (mounted) setState(() {});
          if (processed % 25 == 0) {
            await batch.commit(noResult: true); // progress saved every 25
            batch = ledger.db.batch();
            FlutterForegroundTask.updateService(notificationText: 'Scanned $processed new screenshots');
            await _refresh();
            await Future<void>.delayed(Duration.zero);
          }
        }
      }
    }
    await batch.commit(noResult: true);
  }

  Future<void> _confirm(String q, Future<Object?> Function() act) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        content: Text(q),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Yes')),
        ],
      ),
    );
    if (ok == true) {
      await act();
      await _refresh();
      _snack('Done.');
    }
  }

  Future<void> _sync() async {
    setState(() => syncMsg = 'Syncing...');
    try {
      final key = syncKey ??= await ledger.syncKey();
      final rows = await ledger.forSync();
      final items = rows
          .map((r) => {'id': r['id'], 'title': r['title'], 'deadline': r['deadline'] ?? '', 'link': r['link'], 'action': r['action'], 'bucket': r['bucket']})
          .toList();
      final body = jsonEncode({
        'p_key': key,
        'p_items': items,
        'p_counts': {...c, 'tracked': inLedger, 'sent': sent, 'done': done},
      });
      final cl = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      final req = await cl.postUrl(Uri.parse('$_sbUrl/rest/v1/rpc/st_sync'));
      req.headers
        ..set('apikey', _sbKey)
        ..set('Content-Type', 'application/json');
      req.add(utf8.encode(body));
      final res = await req.close();
      await res.drain<void>();
      cl.close();
      setState(() => syncMsg = res.statusCode == 200 ? 'Synced ${items.length} items to the web report.' : 'Sync failed (${res.statusCode}).');
    } catch (_) {
      setState(() => syncMsg = 'Sync failed. Check your connection.');
    }
  }

  Future<void> _checkUpdate() async {
    try {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final req = await c.getUrl(Uri.parse('https://api.github.com/repos/DavidMarkNjogu/screenshot-triage/releases/latest'));
      req.headers.set('User-Agent', 'screenshot-triage');
      final res = await req.close();
      final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
      final n = int.tryParse((j['tag_name'] as String).replaceFirst('build-', ''));
      final assets = j['assets'] as List;
      c.close();
      if (n != null && n > kBuild && assets.isNotEmpty && mounted) {
        setState(() {
          latestBuild = n;
          updateUrl = assets.first['browser_download_url'] as String;
        });
      }
    } catch (_) {}
  }

  Future<void> _update() async {
    final ok = await launchUrl(Uri.parse(updateUrl!), mode: LaunchMode.externalApplication);
    if (!ok && mounted) _snack('Could not open the browser.');
  }

  Future<void> _tossRest() async {
    final rows = await ledger.q("bucket='maybe' AND gone IS NULL");
    final ids = [for (final r in rows) if (!isProtected(r)) r['id'] as String];
    final safe = rows.length - ids.length;
    if (ids.isEmpty) return _snack('Nothing to toss. $safe maybes are protected.');
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        content: Text('Toss ${ids.length} maybes? $safe with links, dates, amounts, codes or opportunity words stay for you to review. Nothing is deleted from your phone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(style: _solid(kRed), onPressed: () => Navigator.pop(d, true), child: const Text('Toss')),
        ],
      ),
    );
    if (ok != true) return;
    await ledger.archive(ids);
    await _refresh();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Tossed ${ids.length}.'),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () async {
          await ledger.archive(ids, undo: true);
          await _refresh();
        },
      ),
    ));
  }

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _export() async {
    final (text, n, batch) = await ledger.exportBatch();
    if (n == 0) return _snack('Nothing to send. Scan first, or review your Maybes.');
    await Clipboard.setData(ClipboardData(text: text));
    await _refresh();
    _snack('Batch $batch copied ($n items). Paste it into Claude.');
  }

  Future<void> _import() async {
    final d = await Clipboard.getData('text/plain');
    final n = await ledger.importResults(d?.text ?? '');
    await _refresh();
    if (n > 0) _sync();
    _snack(n == 0 ? 'No valid lines found. Copy Claude\'s reply first.' : '$n items added to your report.');
  }

  Future<void> _go(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    await _refresh();
  }

  Widget _tile(IconData icon, String name, VoidCallback? onTap) => Expanded(
        child: Card(
          margin: const EdgeInsets.symmetric(horizontal: 4),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Column(children: [Icon(icon, color: kGreen), const SizedBox(height: 8), Text(name)]),
            ),
          ),
        ),
      );

  Widget _ring() {
    const goal = _ReviewState.goal;
    return Center(
      child: Container(
        width: 210,
        height: 210,
        decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: [BoxShadow(color: kGreen.withAlpha(today > 0 ? 50 : 20), blurRadius: 60)]),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: (today / goal).clamp(0.0, 1.0)),
          duration: const Duration(milliseconds: 900),
          curve: Curves.easeOutCubic,
          builder: (_, v, __) => Stack(fit: StackFit.expand, children: [
            CircularProgressIndicator(value: v, strokeWidth: 14, strokeCap: StrokeCap.round, color: kGreen, backgroundColor: kCard),
            Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text('$today', style: GoogleFonts.spaceGrotesk(fontSize: 56, fontWeight: FontWeight.w700)),
              Text('of $goal today', style: const TextStyle(color: Colors.white54)),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _stat(String big, String small) => Column(children: [
        Text(big, style: GoogleFonts.spaceGrotesk(fontSize: 22, fontWeight: FontWeight.w700, color: kGreen)),
        Text(small, style: const TextStyle(fontSize: 12, color: Colors.white54)),
      ]);

  Widget _stack() {
    final top = soon.take(3).toList();
    final t = DateUtils.dateOnly(DateTime.now());
    if (top.isEmpty) return const Padding(padding: EdgeInsets.all(8), child: Text('No dated opportunities yet.', style: TextStyle(color: Colors.white54)));
    return SizedBox(
      height: 92.0 + (top.length - 1) * 14,
      child: Stack(children: [
        for (var k = top.length - 1; k >= 0; k--)
          Positioned(
            top: k * 14.0,
            left: k * 12.0,
            right: k * 12.0,
            height: 92,
            child: GestureDetector(
              onTap: () => _go(Closing(ledger: ledger)),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: kCard,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: top[k].due!.difference(t).inDays <= 3 ? kRed : Colors.white12),
                  boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 14, offset: Offset(0, 6))],
                ),
                child: k > 0
                    ? null
                    : Row(children: [
                        Expanded(child: Text(top[0].title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16))),
                        const SizedBox(width: 12),
                        Countdown(top[0].due!.difference(t).inDays),
                      ]),
              ),
            ),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final newCount = scanning ? (device - inLedger).clamp(0, limit) : null;
    final idle = ready && !scanning;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text('Screenshot Triage', style: GoogleFonts.spaceGrotesk(fontSize: 28, fontWeight: FontWeight.w700)),
            Text('Tracked in ledger: $inLedger  |  Build $kBuild', style: const TextStyle(fontSize: 12, color: Colors.white54)),
            if (newCount != null) ...[
              const SizedBox(height: 12),
              Text('New this scan: $processed / $newCount${sw.elapsedMilliseconds > 5000 ? '  (${(processed * 60000 / sw.elapsedMilliseconds).round()} per min)' : ''}'),
              const SizedBox(height: 6),
              const LinearProgressIndicator(),
            ],
            if (updateUrl != null)
              Card(
                margin: const EdgeInsets.only(top: 12),
                child: ListTile(
                  title: Text('Update available (build $latestBuild)'),
                  subtitle: const Text('Your data stays. Download, then open the file to install.'),
                  trailing: FilledButton(onPressed: _update, child: const Text('Update')),
                ),
              ),
            if (msg != null) Text(msg!),
            const SizedBox(height: 24),
            _ring(),
            const SizedBox(height: 16),
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _stat('$streak', 'day streak'),
              _stat('${xp ~/ 500 + 1}', 'level'),
              _stat('$xp', 'XP'),
              _stat('${c['keep'] ?? 0}', 'kept'),
            ]),
            const SizedBox(height: 20),
            FilledButton.icon(
              icon: const Icon(Icons.style_outlined),
              style: FilledButton.styleFrom(padding: const EdgeInsets.all(18), textStyle: GoogleFonts.spaceGrotesk(fontSize: 18, fontWeight: FontWeight.w700)),
              onPressed: !ready ? null : () async {
                await Navigator.push(context, MaterialPageRoute(builder: (_) => Review(ledger: ledger)));
                final n = await ledger.resort();
                await _refresh();
                if (n > 0) _snack('Your taps sorted $n more.');
              },
              label: Text('Review maybes (${c['maybe'] ?? 0})'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              icon: const Icon(Icons.document_scanner_outlined),
              style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(16)),
              onPressed: (scanning || !ready) ? null : _scan,
              label: const Text('Scan new screenshots'),
            ),
            const SizedBox(height: 6),
            Wrap(spacing: 8, alignment: WrapAlignment.center, children: [
              for (final v in [100, 300, 1000, 1 << 30])
                ChoiceChip(label: Text(v > 100000 ? 'All' : 'Newest $v'), selected: limit == v, onSelected: scanning ? null : (_) => setState(() => limit = v)),
              ActionChip(
                label: Text(since == null ? 'Any date' : 'Since ${since!.toIso8601String().substring(0, 10)}'),
                onPressed: scanning
                    ? null
                    : () async {
                        final d = await showDatePicker(context: context, initialDate: DateTime.now(), firstDate: DateTime(2018), lastDate: DateTime.now());
                        setState(() => since = d);
                      },
              ),
            ]),
            const SizedBox(height: 20),
            InkWell(
              onTap: !ready ? null : () => _go(Closing(ledger: ledger)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  Text('Closing soon', style: GoogleFonts.spaceGrotesk(fontSize: 20, fontWeight: FontWeight.w700)),
                  const Icon(Icons.chevron_right),
                ]),
              ),
            ),
            _stack(),
            const SizedBox(height: 20),
            Row(children: [
              _tile(Icons.search, 'Search all', !ready ? null : () => _go(Browse(ledger: ledger))),
              _tile(Icons.cleaning_services_outlined, 'Clean up', !idle ? null : () => _go(Cleanup(ledger: ledger))),
              _tile(Icons.laptop_outlined, 'Laptop', !idle ? null : () => _go(LaptopPage(ledger: ledger))),
            ]),
            const SizedBox(height: 12),
            ExpansionTile(
              title: const Text('More'),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Scans only your Screenshots folder. Images go nowhere except your own laptop, if you connect it. Text leaves only when you copy a batch, and your report when it syncs.'),
                _row('Keep', '${c['keep'] ?? 0}'),
                _row('Maybe', '${c['maybe'] ?? 0}'),
                _row('Toss', '${c['toss'] ?? 0}'),
                _row('Duplicates', '${c['dup'] ?? 0}'),
                _row('Private, text not kept', '${c['private'] ?? 0}'),
                _row('Sent, waiting for Claude', '$sent'),
                _row('In report', '$done'),
                if (why.isNotEmpty) Text('Why toss/maybe: ${why.join('  |  ')}', style: const TextStyle(fontSize: 12)),
                Text('OCR sample: $sample', style: const TextStyle(fontSize: 12)),
                const SizedBox(height: 10),
                FilledButton(style: _solid(kRed), onPressed: !idle ? null : _tossRest, child: const Text('Toss the rest')),
                const SizedBox(height: 10),
              OutlinedButton(
                onPressed: !ready ? null : _export,
                child: const Padding(padding: EdgeInsets.all(12), child: Text('3. Copy next batch for Claude')),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: !ready ? null : _import,
                child: const Padding(padding: EdgeInsets.all(12), child: Text('4. Paste Claude\'s reply')),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: !ready ? null : () => Navigator.push(context, MaterialPageRoute(builder: (_) => Report(ledger: ledger))),
                child: const Padding(padding: EdgeInsets.all(12), child: Text('5. Open report')),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: !ready ? null : _sync,
                child: const Padding(padding: EdgeInsets.all(12), child: Text('6. Sync report to web')),
              ),
              if (syncMsg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(syncMsg)),
              if (syncKey != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Web sync key (tap to copy)'),
                  subtitle: Text(syncKey!),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: syncKey!));
                    _snack('Key copied');
                  },
                ),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: (!ready || scanning) ? null : () => _confirm('Re-scan the items that failed OCR? Their results are cleared so the next scan reads them again.', () => ledger.clearErrors()),
                    child: const Text('Re-scan errors'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    style: _solid(kRed),
                    onPressed: (!ready || scanning) ? null : () => _confirm('Reset the ledger? All scan results and your report are erased from this phone. Your screenshots are not touched.', () => ledger.resetAll()),
                    child: const Text('Reset ledger'),
                  ),
                ),
              ]),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(String k, String v, {bool big = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(k, style: const TextStyle(fontSize: 16)),
            Text(v, style: GoogleFonts.spaceGrotesk(fontSize: big ? 30 : 20, fontWeight: FontWeight.w600)),
          ],
        ),
      );
}

// ---------- Review the Maybe pile (zero tokens) ----------
class Review extends StatefulWidget {
  final Ledger ledger;
  const Review({super.key, required this.ledger});
  @override
  State<Review> createState() => _ReviewState();
}

class _ReviewState extends State<Review> {
  List<Map<String, Object?>> items = [];
  int i = 0;
  bool loaded = false;

  @override
  void initState() {
    super.initState();
    widget.ledger.q("bucket='maybe' AND gone IS NULL", order: 'created DESC').then((r) => setState(() {
          items = r;
          loaded = true;
        }));
    widget.ledger.db.query('meta', where: 'k=?', whereArgs: [_dayKey]).then((r) {
      if (mounted && r.isNotEmpty) setState(() => today += int.tryParse('${r.first['v']}') ?? 0);
    });
  }

  static const goal = 50;
  final String _dayKey = 'cleared:${DateTime.now().toIso8601String().substring(0, 10)}';
  final pull = ValueNotifier<double>(0);
  int today = 0, combo = 0, kept = 0;
  DateTime last = DateTime(2000);
  var card = GlobalKey<SwipeCardState>();

  @override
  void dispose() {
    pull.dispose();
    super.dispose();
  }

  Future<void> _count() => widget.ledger.db.insert('meta', {'k': _dayKey, 'v': '$today'}, conflictAlgorithm: ConflictAlgorithm.replace);

  void _reward(String b) {
    final now = DateTime.now();
    combo = now.difference(last).inSeconds < 4 ? combo + 1 : 1;
    last = now;
    today++;
    if (b == 'keep') kept++;
    b == 'keep' ? HapticFeedback.mediumImpact() : HapticFeedback.lightImpact();
    if (today == goal) {
      HapticFeedback.heavyImpact();
      burst(context, count: 120);
      showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          backgroundColor: kCard,
          title: Text('Goal done', textAlign: TextAlign.center, style: GoogleFonts.spaceGrotesk(fontSize: 34, color: kGreen, fontWeight: FontWeight.w700)),
          content: Text('$goal cleared today. +${goal * 10} XP', textAlign: TextAlign.center),
          actions: [FilledButton(onPressed: () => Navigator.pop(d), child: const Text('Keep going'))],
        ),
      );
    } else if (combo % 10 == 0) {
      burst(context, count: 40, at: const Alignment(0, -0.6));
    }
  }

  Widget _under(int k, int depth) => ValueListenableBuilder<double>(
        valueListenable: pull,
        child: Material(elevation: 3, color: kBg, child: shot(items[k]['id'] as String)),
        builder: (_, p, child) {
          final d = depth - p.clamp(0.0, 1.0);
          return Transform.translate(offset: Offset(0, -14 * d), child: Transform.scale(scale: 1 - 0.07 * d, child: child));
        },
      );

  Widget _round(String name, IconData icon, Color color, VoidCallback onTap) => Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: [BoxShadow(color: color.withAlpha(90), blurRadius: 28)]),
          child: IconButton.filled(
            onPressed: onTap,
            icon: Icon(icon, size: 34),
            style: IconButton.styleFrom(backgroundColor: color, foregroundColor: kBg, fixedSize: const Size(76, 76)),
          ),
        ),
        const SizedBox(height: 6),
        Text(name),
      ]);

  Widget _scoreBar() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: Column(children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(today >= goal ? 'Daily goal done: $today' : 'Today $today of $goal'),
            if (combo >= 3) Text('Combo $combo', style: GoogleFonts.spaceGrotesk(fontSize: 20, fontWeight: FontWeight.w700, color: kGreen)),
            Text('Kept $kept'),
          ]),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: (today / goal).clamp(0.0, 1.0), minHeight: 8, borderRadius: BorderRadius.circular(4), color: kGreen),
        ]),
      );

  Future<void> _decide(String b) async {
    final id = items[i]['id'] as String;
    _reward(b);
    setState(() {
      i++;
      pull.value = 0;
      card = GlobalKey<SwipeCardState>();
    });
    await widget.ledger.setBucket(id, b);
    await _count();
  }

  Future<void> _undo() async {
    final r = items[i - 1];
    await widget.ledger.restore(r['id'] as String, r['bucket'], r['status']);
    setState(() {
      i--;
      if (today > 0) today--;
      combo = 0;
      pull.value = 0;
      card = GlobalKey<SwipeCardState>();
    });
    await _count();
  }

  List<Widget> get _actions => [if (i > 0) IconButton(onPressed: _undo, tooltip: 'Undo', icon: const Icon(Icons.undo))];

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (i >= items.length) {
      return Scaffold(appBar: AppBar(title: const Text('Maybes'), actions: _actions), body: Center(child: Text('Pile cleared. $today done today, $kept kept this round.', textAlign: TextAlign.center, style: GoogleFonts.spaceGrotesk(fontSize: 24))));
    }
    final r = items[i];
    return Scaffold(
      appBar: AppBar(title: Text('Maybe ${i + 1} of ${items.length}'), actions: _actions),
      body: Column(
        children: [
          _scoreBar(),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 34, 20, 0),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (i + 2 < items.length) _under(i + 2, 2),
                  if (i + 1 < items.length) _under(i + 1, 1),
                  SwipeCard(key: card, pull: pull, onDone: _decide, child: shot(r['id'] as String)),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _round('Toss', Icons.close, kRed, () => card.currentState?.fling('toss')),
              _round('Keep', Icons.favorite, kGreen, () => card.currentState?.fling('keep')),
            ]),
          ),
        ],
      ),
    );
  }
}

// ---------- Swipe card: follows the finger and tilts ----------
class SwipeCard extends StatefulWidget {
  final Widget child;
  final void Function(String) onDone;
  final ValueNotifier<double>? pull;
  const SwipeCard({super.key, required this.child, required this.onDone, this.pull});
  @override
  State<SwipeCard> createState() => SwipeCardState();
}

class SwipeCardState extends State<SwipeCard> with SingleTickerProviderStateMixin {
  late final AnimationController x = AnimationController.unbounded(vsync: this, value: 0);
  bool gone = false;

  @override
  void initState() {
    super.initState();
    x.addListener(() {
      if (mounted) widget.pull?.value = x.value.abs() / (MediaQuery.of(context).size.width * 0.5);
    });
  }

  @override
  void dispose() {
    x.dispose();
    super.dispose();
  }

  Future<void> fling(String b) async {
    if (gone) return;
    gone = true;
    final w = MediaQuery.of(context).size.width;
    await x.animateTo(b == 'keep' ? w * 1.5 : -w * 1.5, duration: const Duration(milliseconds: 160), curve: Curves.easeIn);
    if (mounted) widget.onDone(b);
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    return GestureDetector(
      onHorizontalDragUpdate: (d) {
        if (!gone) x.value += d.delta.dx;
      },
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (x.value > w * 0.22 || v > 500) {
          fling('keep');
        } else if (x.value < -w * 0.22 || v < -500) {
          fling('toss');
        } else {
          x.animateTo(0, duration: const Duration(milliseconds: 140), curve: Curves.easeOut);
        }
      },
      child: AnimatedBuilder(
        animation: x,
        child: Container(color: kBg, child: widget.child),
        builder: (_, child) {
          final f = (x.value / w).clamp(-1.0, 1.0);
          return Transform(
            alignment: Alignment.bottomCenter,
            transform: Matrix4.identity()
              ..setEntry(3, 2, 0.001)
              ..setTranslationRaw(x.value, 0, 0)
              ..rotateZ(f * 0.22)
              ..rotateY(-f * 0.6),
            child: DecoratedBox(
              decoration: BoxDecoration(boxShadow: [BoxShadow(color: (f >= 0 ? kGreen : kRed).withAlpha((f.abs() * 400).clamp(0, 190).round()), blurRadius: 48, spreadRadius: 6)]),
              child: Stack(fit: StackFit.expand, children: [
              child!,
              if (f != 0)
                Align(
                  alignment: const Alignment(0, -0.8),
                  child: Opacity(
                    opacity: (f.abs() * 4).clamp(0.0, 1.0),
                    child: Container(
                      color: f > 0 ? kGreen : kRed,
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
                      child: Text(f > 0 ? 'Keep' : 'Toss', style: const TextStyle(color: kBg, fontSize: 24, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ),
            ])),
          );
        },
      ),
    );
  }
}

String _when(Object? sec) {
  if (sec == null) return 'date unknown';
  return DateTime.fromMillisecondsSinceEpoch((sec as int) * 1000).toString().substring(0, 16);
}

// ---------- Search: text, bucket, date and time of day ----------
class Browse extends StatefulWidget {
  final Ledger ledger;
  const Browse({super.key, required this.ledger});
  @override
  State<Browse> createState() => _BrowseState();
}

class _BrowseState extends State<Browse> {
  List<Map<String, Object?>> rows = [];
  String term = '', bucket = 'all';
  DateTime? day;
  TimeOfDay from = const TimeOfDay(hour: 0, minute: 0), to = const TimeOfDay(hour: 23, minute: 59);
  int req = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final mine = ++req;
    final where = <String>['1 = 1'];
    final args = <Object>[];
    if (bucket != 'all') {
      where.add('bucket = ?');
      args.add(bucket);
    }
    final d = day;
    if (d != null) {
      where.add('created >= ? AND created < ?');
      args.add(DateTime(d.year, d.month, d.day, from.hour, from.minute).millisecondsSinceEpoch ~/ 1000);
      args.add(DateTime(d.year, d.month, d.day, to.hour, to.minute).millisecondsSinceEpoch ~/ 1000 + 60);
    }
    final query = searchWords(term);
    var r = await widget.ledger.db.query('shots', where: where.join(' AND '), whereArgs: args, orderBy: 'created DESC', limit: query.isEmpty ? 200 : null);
    if (query.isNotEmpty) {
      final hits = <(int, Map<String, Object?>)>[];
      for (var k = 0; k < r.length; k++) {
        if (k % 500 == 499) {
          await Future<void>.delayed(Duration.zero); // stay responsive on a big ledger
          if (!mounted || mine != req) return; // a newer keystroke took over
        }
        final score = searchScore(query, (r[k]['text'] as String?) ?? '');
        if (score > 0) hits.add((score, r[k]));
      }
      hits.sort((a, b) => a.$1 != b.$1 ? b.$1 - a.$1 : ((b.$2['created'] as int?) ?? 0) - ((a.$2['created'] as int?) ?? 0));
      r = [for (final h in hits.take(200)) h.$2];
    }
    if (mounted && mine == req) setState(() => rows = r);
  }

  Future<void> _pickDay() async {
    final d = await showDatePicker(context: context, initialDate: day ?? DateTime.now(), firstDate: DateTime(2018), lastDate: DateTime.now());
    if (d == null) return;
    day = d;
    _load();
  }

  Future<void> _pickTime(bool start) async {
    final t = await showTimePicker(context: context, initialTime: start ? from : to);
    if (t == null) return;
    start ? from = t : to = t;
    _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('Search (${rows.length}${rows.length == 200 ? '+' : ''})')),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              decoration: const InputDecoration(labelText: 'Any words you remember', prefixIcon: Icon(Icons.search)),
              onChanged: (v) {
                term = v.trim();
                _load();
              },
            ),
          ),
          Wrap(spacing: 6, children: [
            for (final b in ['all', 'keep', 'maybe', 'toss', 'private'])
              ChoiceChip(
                label: Text(b),
                selected: bucket == b,
                onSelected: (_) {
                  bucket = b;
                  _load();
                },
              ),
            ActionChip(label: Text(day == null ? 'Any date' : day.toString().substring(0, 10)), onPressed: _pickDay),
            if (day != null) ...[
              ActionChip(label: Text('From ${from.format(context)}'), onPressed: () => _pickTime(true)),
              ActionChip(label: Text('To ${to.format(context)}'), onPressed: () => _pickTime(false)),
              ActionChip(
                label: const Text('Clear date'),
                onPressed: () {
                  day = null;
                  _load();
                },
              ),
            ],
          ]),
          Expanded(
            child: ListView.builder(
              itemCount: rows.length,
              itemBuilder: (_, k) {
                final r = rows[k];
                return ListTile(
                  leading: SizedBox(width: 48, height: 56, child: shot(r['id'] as String, fit: BoxFit.cover, w: 120, h: 200)),
                  title: Text(r['bucket'] == 'private' ? 'Looks like: ${r['reason']}' : ((r['text'] as String?) ?? '').replaceAll(RegExp(r'\s+'), ' '), maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${_when(r['created'])}  |  ${r['bucket']}'),
                  onTap: () async {
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => Detail(ledger: widget.ledger, row: r)));
                    _load();
                  },
                );
              },
            ),
          ),
        ]),
      );
}

// Image on top, extracted text below it like a status caption.
class Detail extends StatelessWidget {
  final Ledger ledger;
  final Map<String, Object?> row;
  const Detail({super.key, required this.ledger, required this.row});

  @override
  Widget build(BuildContext context) {
    final id = row['id'] as String;
    Future<void> set(String b) async {
      await ledger.setBucket(id, b);
      if (context.mounted) Navigator.pop(context);
    }

    final private = row['bucket'] == 'private';
    return Scaffold(
      appBar: AppBar(title: Text(_when(row['created']))),
      body: SafeArea(
        child: Column(children: [
          Expanded(flex: 3, child: SizedBox(width: double.infinity, child: Hero(tag: id, child: shot(id)))),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SizedBox(width: double.infinity, child: SelectableText(private ? 'This looks like: ${row['reason']}. Its text was not saved and is never copied or synced.' : (row['text'] as String?) ?? '')),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              if (private)
                Expanded(
                  child: OutlinedButton(
                    onPressed: () async {
                      await ledger.notPrivate(id);
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: Text(row['status'] == 'done' ? 'Not private' : 'Not private. Then scan All, Any date'),
                  ),
                )
              else ...[
                Expanded(child: FilledButton(style: _solid(kRed), onPressed: () => set('toss'), child: const Text('Toss'))),
                const SizedBox(width: 12),
                Expanded(child: FilledButton(style: _solid(kGreen), onPressed: () => set('keep'), child: const Text('Keep'))),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

// ---------- Closing soon: deadlines and links read on the phone ----------
String _titleOf(String text) {
  final lines = text.split('\n').map((l) => l.trim()).where((l) => l.length > 12).toList();
  if (lines.isEmpty) return text.trim();
  return lines.firstWhere((l) => opportunityWords.hasMatch(l), orElse: () => lines.first);
}

typedef Opp = ({String id, String title, DateTime? due, String? link, String mark, List<String> warn, String? comment});

/// Every opportunity with its date: from screenshots, and from links the laptop passed on.
Future<List<Opp>> loadOpps(Ledger ledger) async {
  final db = ledger.db;
  final marks = await ledger.marks();
  final rows = await db.query('shots', where: "bucket IN ('keep','maybe')", orderBy: 'created DESC');
  final seen = <String>{};
  final out = <Opp>[];
  for (final r in rows) {
    final text = (r['text'] as String?) ?? '';
    final done = r['status'] == 'done';
    if (!done && (!opportunityWords.hasMatch(text) || text.contains('Triage these screenshots') || text.contains('Scans only your Screenshots'))) continue;
    final shotAt = DateTime.fromMillisecondsSinceEpoch(((r['created'] as int?) ?? 0) * 1000);
    final title = done ? '${r['title']}' : _titleOf(text);
    final due = DateTime.tryParse('${r['deadline']}') ?? findDeadline(text, shotAt);
    final id = r['id'] as String;
    final mark = marks[id] ?? '';
    if (mark.isEmpty && !seen.add('${title.toLowerCase()}|$due')) continue;
    out.add((id: id, title: title, due: due, link: (r['link'] as String?) ?? linkRe.firstMatch(text)?[0], mark: mark, warn: warnings(text), comment: commentWord(text)));
  }
  for (final r in await db.query('links')) {
    final id = 'link:${r['url']}', warn = (r['warnings'] as String?) ?? '';
    out.add((id: id, title: '${r['title']}', due: DateTime.tryParse('${r['due']}'), link: r['url'] as String, mark: marks[id] ?? '', warn: warn.isEmpty ? [] : warn.split(', '), comment: r['comment'] as String?));
  }
  return out;
}

class Closing extends StatefulWidget {
  final Ledger ledger;
  const Closing({super.key, required this.ledger});
  @override
  State<Closing> createState() => _ClosingState();
}

class _ClosingState extends State<Closing> {
  List<Opp>? all;
  String tab = 'Closing soon';
  final scroll = ScrollController();

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final out = await loadOpps(widget.ledger);
    if (mounted) setState(() => all = out);
  }

  Future<void> _mark(Opp o, String m) async {
    if (m != 'dismissed') {
      HapticFeedback.mediumImpact();
      burst(context, count: m == 'applied' ? 90 : 30);
    }
    await widget.ledger.db.insert('marks', {'id': o.id, 'mark': m}, conflictAlgorithm: ConflictAlgorithm.replace);
    await _load();
  }

  Future<void> _apply(Opp o) async {
    final link = o.link!;
    final url = Uri.tryParse(link.toLowerCase().startsWith('http') ? link : 'https://$link');
    if (url != null && await launchUrl(url, mode: LaunchMode.externalApplication)) await _mark(o, 'applied');
  }

  List<Opp> _in(String t) {
    final today = DateUtils.dateOnly(DateTime.now());
    final list = (all ?? <Opp>[]).where((o) {
      if (t == 'Saved') return o.mark == 'saved';
      if (t == 'Applied') return o.mark == 'applied';
      if (o.mark.isNotEmpty) return false;
      if (t == 'No date') return o.due == null;
      return o.due != null && !o.due!.isBefore(today);
    }).toList();
    if (t != 'No date') list.sort((a, b) => (a.due ?? DateTime(9999)).compareTo(b.due ?? DateTime(9999)));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final list = _in(tab);
    return Scaffold(
      appBar: AppBar(title: Text(tab)),
      body: all == null
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              Wrap(spacing: 6, children: [
                for (final t in ['Closing soon', 'No date', 'Saved', 'Applied'])
                  ChoiceChip(label: Text('$t (${_in(t).length})'), selected: tab == t, onSelected: (_) => setState(() => tab = t)),
              ]),
              Expanded(
                child: list.isEmpty
                    ? const Center(child: Text('Nothing here yet.'))
                    : ListView.builder(
                        controller: scroll,
                        itemCount: list.length,
                        itemBuilder: (_, k) {
                          final o = list[k];
                          final days = o.due?.difference(DateUtils.dateOnly(DateTime.now())).inDays;
                          return Tip(
                            scroll: scroll,
                            child: Card(
                            elevation: 4,
                            margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                            child: Column(children: [
                              ListTile(
                                leading: SizedBox(width: 48, height: 72, child: o.id.startsWith('link:') ? const Icon(Icons.link) : Hero(tag: o.id, child: shot(o.id, fit: BoxFit.cover, w: 120, h: 200))),
                                trailing: days == null || days < 0 ? null : Countdown(days),
                                title: Text(o.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                                subtitle: Text('${o.due == null ? 'No date found' : '${o.due.toString().substring(0, 10)}  (${days == 0 ? 'today' : '$days days'})'}${o.link == null ? '' : '\n${o.link}'}${o.comment == null ? '' : '\nComment to get the link: ${o.comment}'}${o.warn.isEmpty ? '' : '\nCheck first: ${o.warn.join(', ')}'}'),
                                onTap: () async {
                                  final r = await widget.ledger.db.query('shots', where: 'id=?', whereArgs: [o.id]);
                                  if (!context.mounted || r.isEmpty) return;
                                  await Navigator.push(context, MaterialPageRoute(builder: (_) => Detail(ledger: widget.ledger, row: r.first)));
                                  _load();
                                },
                              ),
                              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                                TextButton(style: TextButton.styleFrom(foregroundColor: kRed), onPressed: () => _mark(o, 'dismissed'), child: const Text('Not interested')),
                                if (o.mark != 'saved') TextButton(onPressed: () => _mark(o, 'saved'), child: const Text('Save')),
                                if (o.link != null) FilledButton(style: _solid(kGreen), onPressed: () => _apply(o), child: const Text('Apply')),
                                const SizedBox(width: 12),
                              ]),
                              const SizedBox(height: 8),
                            ]),
                          ));
                        },
                      ),
              ),
            ]),
    );
  }
}

// ---------- Report: sorted by deadline, expired archived ----------
class Report extends StatelessWidget {
  final Ledger ledger;
  const Report({super.key, required this.ledger});

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    return Scaffold(
      appBar: AppBar(title: const Text('Report')),
      body: FutureBuilder<List<Map<String, Object?>>>(
        future: ledger.q("status='done'", order: 'deadline IS NULL, deadline ASC'),
        builder: (_, s) {
          final all = s.data ?? [];
          if (s.data == null) return const Center(child: CircularProgressIndicator());
          if (all.isEmpty) return const Center(child: Text('Nothing yet. Paste Claude\'s reply first.'));
          final live = all.where((r) => r['deadline'] == null || (r['deadline'] as String).compareTo(today) >= 0).toList();
          final old = all.where((r) => !live.contains(r)).toList();
          Widget tile(Map<String, Object?> r, {bool dim = false}) => ListTile(
                title: Text('${r['title']}', style: TextStyle(color: dim ? Colors.white54 : null)),
                subtitle: Text('${r['deadline'] ?? 'no deadline'}  |  ${r['action']}${r['link'] != null ? '\n${r['link']}' : ''}'),
                isThreeLine: r['link'] != null,
                onTap: r['link'] == null
                    ? null
                    : () {
                        Clipboard.setData(ClipboardData(text: '${r['link']}'));
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Link copied')));
                      },
              );
          return ListView(children: [
            ...live.map(tile),
            if (old.isNotEmpty) ExpansionTile(title: Text('Expired (${old.length})'), children: old.map((r) => tile(r, dim: true)).toList()),
          ]);
        },
      ),
    );
  }
}
