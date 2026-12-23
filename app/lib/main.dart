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

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1F5C4A)),
      scaffoldBackgroundColor: const Color(0xFFF6F2EA),
    );
    return MaterialApp(
      title: 'Screenshot Triage',
      debugShowCheckedModeBanner: false,
      theme: base.copyWith(textTheme: GoogleFonts.dmSansTextTheme(base.textTheme)),
      home: const Home(),
    );
  }
}

// ---------- Free triage rules (no AI) ----------
final _rules = <RegExp, int>{
  RegExp(r'scholarship|bursary|fellowship|grant|stipend|internship|hackathon|competition|challenge|apply|application|deadline|closing date|register|registration|opportunit|fully funded|vacanc|job|hiring|recruit|call for', caseSensitive: false): 2,
  RegExp(r'\b(ksh|kes|usd|\$|eur|gbp)\s?\d|\d[\d,]*\s?(ksh|kes|usd)\b', caseSensitive: false): 1,
  RegExp(r'https?://|www\.|\.com|\.org|\.ac\.ke|bit\.ly', caseSensitive: false): 1,
  RegExp(r'\b\d{1,2}(st|nd|rd|th)?\s(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*|\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s\d{1,2}', caseSensitive: false): 1,
  RegExp(r'[\w.]+@[\w.]+\.\w+'): 1,
};

({String bucket, int score, String reason}) triage(String text) {
  final t = text.trim();
  if (t.length < 15) return (bucket: 'toss', score: 0, reason: 'little text');
  var s = 0;
  final hits = <String>[];
  _rules.forEach((re, w) {
    if (re.hasMatch(t)) {
      s += w;
      hits.add(re.pattern.split('|').first);
    }
  });
  final b = s >= 3 ? 'keep' : (s >= 1 ? 'maybe' : 'toss');
  return (bucket: b, score: s, reason: hits.isEmpty ? 'no signals' : 'signals');
}

// Bulk toss never touches these: opportunities, links, dates, amounts, codes, failed reads.
final _protect = <RegExp>[
  _rules.keys.elementAt(0),
  _rules.keys.elementAt(1),
  _rules.keys.elementAt(3),
  RegExp(r'https?://|www\.|bit\.ly|forms\.gle', caseSensitive: false),
  RegExp(r'\b\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}\b'),
  RegExp(r'\b(code|otp|pin|voucher|ticket|ref|reference)\b', caseSensitive: false),
  RegExp(r'\b(?=[A-Z0-9]*[0-9])(?=[A-Z0-9]*[A-Z])[A-Z0-9]{10}\b'),
];

bool protected(Map<String, Object?> r) {
  final t = (r['text'] as String?) ?? '';
  return ((r['reason'] as String?) ?? '').contains('error') || _protect.any((re) => re.hasMatch(t));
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
      version: 4,
      onCreate: (d, _) async {
        await d.execute('CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT)');
        await d.execute(
          'CREATE TABLE shots(id TEXT PRIMARY KEY, created INT, size INT, sha TEXT, dh INT, text TEXT, bucket TEXT, score INT, reason TEXT, dup_of TEXT, status TEXT, batch INT, title TEXT, deadline TEXT, link TEXT, action TEXT)');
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
      },
    );
  }

  Future<Map<String, int>> counts() async {
    final r = await db.rawQuery('SELECT bucket, COUNT(*) c FROM shots GROUP BY bucket');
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
    final rows = await q(_sendable, order: "CASE status WHEN 'sent' THEN 0 ELSE 1 END, created DESC", limit: 20);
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
  }

  Future<void> _refresh() async {
    c = await ledger.counts();
    inLedger = await ledger.total();
    final w = await ledger.db.rawQuery("SELECT reason, COUNT(*) c FROM shots WHERE bucket IN ('toss','maybe') GROUP BY reason ORDER BY c DESC LIMIT 4");
    why = w.map((r) => '${r['reason']}: ${r['c']}').toList();
    final sm = await ledger.db.rawQuery("SELECT text FROM shots WHERE text != '' ORDER BY rowid DESC LIMIT 1");
    if (sm.isNotEmpty) {
      final t = (sm.first['text'] as String).replaceAll(RegExp(r'\s+'), ' ');
      sample = t.length > 70 ? t.substring(0, 70) : t;
    }
    sent = await ledger.n("status='sent'");
    done = await ledger.n("status='done'");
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
    final paths = await PhotoManager.getAssetPathList(
      type: RequestType.image,
      filterOption: FilterOptionGroup(orders: [OrderOption(type: OrderOptionType.createDate, asc: false)]),
    );
    final shots = paths.where((p) => p.name.toLowerCase().contains('screenshot')).toList();
    if (shots.isEmpty) {
      setState(() {
        scanning = false;
        msg = 'No Screenshots folder found.';
      });
      return;
    }
    var t = 0;
    for (final p in shots) {
      t += await p.assetCountAsync;
    }
    setState(() => device = t);

    final known = (await ledger.db.query('shots', columns: ['id'])).map((r) => r['id'] as String).toSet();
    final shaSeen = {
      for (final r in await ledger.db.query('shots', columns: ['id', 'sha'], where: "bucket != 'dup'")) r['sha'] as String: r['id'] as String
    };
    final kept = (await ledger.db.query('shots', columns: ['id', 'dh', 'text'], where: "bucket != 'dup'"))
        .map((r) => (id: r['id'] as String, dh: r['dh'] as int?, tok: _tokens((r['text'] as String?) ?? '')))
        .toList();
    final ocr = TextRecognizer();
    var batch = ledger.db.batch();

    outer:
    for (final p in shots) {
      final n = await p.assetCountAsync;
      for (var page = 0; page * 200 < n; page++) {
        for (final a in await p.getAssetListPaged(page: page, size: 200)) {
          if (since != null && a.createDateTime.isBefore(since!)) break outer;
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
                final tok = _tokens(text);
                String? dupOf;
                if (dh != null) {
                  for (final k in kept) {
                    if (k.dh != null && _hamming(k.dh!, dh) <= 4 && tok.isNotEmpty && _jaccard(k.tok, tok) >= 0.8) {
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
                  final r = triage(text);
                  row
                    ..['bucket'] = ocrErr != null ? 'maybe' : r.bucket
                    ..['score'] = r.score
                    ..['reason'] = ocrErr ?? r.reason;
                  shaSeen[sha] = a.id;
                  kept.add((id: a.id, dh: dh, tok: tok));
                }
              }
            }
          } catch (e) {
            final m = 'error: ${e.toString().split('\n').first}';
            row['reason'] = m.length > 90 ? m.substring(0, 90) : m;
            row['bucket'] = 'maybe';
          }
          batch.insert('shots', row, conflictAlgorithm: ConflictAlgorithm.ignore);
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
    WakelockPlus.disable();
    FlutterForegroundTask.stopService();
    sw.stop();
    await ocr.close();
    await _refresh();
    setState(() => scanning = false);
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
      final rows = await ledger.q("status='done'");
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
    final rows = await ledger.q("bucket='maybe'");
    final ids = [for (final r in rows) if (!protected(r)) r['id'] as String];
    final safe = rows.length - ids.length;
    if (ids.isEmpty) return _snack('Nothing to toss. $safe maybes are protected.');
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        content: Text('Toss ${ids.length} maybes? $safe with links, dates, amounts, codes or opportunity words stay for you to review. Nothing is deleted from your phone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Toss')),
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

  @override
  Widget build(BuildContext context) {
    final head = GoogleFonts.fraunces(fontSize: 34, fontWeight: FontWeight.w600, color: const Color(0xFF16231E));
    final newCount = scanning ? (device - inLedger).clamp(0, limit) : null;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ListView(
            children: [
              Text('Screenshot\nTriage', style: head),
              const SizedBox(height: 8),
              const Text('Scans only your Screenshots folder. Nothing leaves this phone except the text you choose to copy.'),
              Text('Build $kBuild', style: const TextStyle(fontSize: 12, color: Colors.black45)),
              if (updateUrl != null)
                Card(
                  margin: const EdgeInsets.only(top: 12),
                  child: ListTile(
                    title: Text('Update available (build $latestBuild)'),
                    subtitle: const Text('Your data stays. Download, then open the file to install.'),
                    trailing: FilledButton(onPressed: _update, child: const Text('Update')),
                  ),
                ),
              const SizedBox(height: 24),
              if (ready) ...[
                _row('Tracked in ledger', '$inLedger'),
                if (newCount != null) _row('New this scan', '$processed / $newCount'),
                if (scanning && sw.elapsedMilliseconds > 5000) _row('Speed', '${(processed * 60000 / sw.elapsedMilliseconds).round()} per min'),
                const Divider(height: 28),
                _row('Keep', '${c['keep'] ?? 0}', big: true),
                _row('Maybe (your eye)', '${c['maybe'] ?? 0}'),
                _row('Toss', '${c['toss'] ?? 0}'),
                _row('Duplicates', '${c['dup'] ?? 0}'),
                _row('Sent, waiting for Claude', '${sent}'),
                _row('In report', '${done}'),
                if (why.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Why toss/maybe: ${why.join('  |  ')}', style: const TextStyle(fontSize: 13))),
                Padding(padding: const EdgeInsets.only(top: 4), child: Text('OCR sample: $sample', style: const TextStyle(fontSize: 13))),
                if (scanning) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
              ],
              if (msg != null) Text(msg!),
              const SizedBox(height: 20),
              Wrap(spacing: 8, children: [
                for (final v in [100, 300, 1000, 1 << 30])
                  ChoiceChip(
                    label: Text(v > 100000 ? 'All' : 'Newest $v'),
                    selected: limit == v,
                    onSelected: scanning ? null : (_) => setState(() => limit = v),
                  ),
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
              const SizedBox(height: 10),
              FilledButton(
                onPressed: (scanning || !ready) ? null : _scan,
                child: const Padding(padding: EdgeInsets.all(12), child: Text('1. Scan new screenshots')),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: !ready ? null : () async {
                  await Navigator.push(context, MaterialPageRoute(builder: (_) => Review(ledger: ledger)));
                  _refresh();
                },
                child: Padding(padding: const EdgeInsets.all(12), child: Text('2. Review maybes (${c['maybe'] ?? 0})')),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: TextButton(onPressed: (!ready || scanning) ? null : _tossRest, child: const Text('Toss the rest'))),
                Expanded(
                  child: TextButton(
                    onPressed: !ready ? null : () async {
                      await Navigator.push(context, MaterialPageRoute(builder: (_) => Tossed(ledger: ledger)));
                      _refresh();
                    },
                    child: const Text('Search tossed'),
                  ),
                ),
              ]),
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
                  child: TextButton(
                    onPressed: (!ready || scanning) ? null : () => _confirm('Re-scan the items that failed OCR? Their results are cleared so the next scan reads them again.', () => ledger.clearErrors()),
                    child: const Text('Re-scan errors'),
                  ),
                ),
                Expanded(
                  child: TextButton(
                    onPressed: (!ready || scanning) ? null : () => _confirm('Reset the ledger? All scan results and your report are erased from this phone. Your screenshots are not touched.', () => ledger.resetAll()),
                    child: const Text('Reset ledger'),
                  ),
                ),
              ]),
            ],
          ),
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
            Text(v, style: GoogleFonts.fraunces(fontSize: big ? 30 : 20, fontWeight: FontWeight.w600)),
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
    widget.ledger.q("bucket='maybe'", order: 'created DESC').then((r) => setState(() {
          items = r;
          loaded = true;
        }));
  }

  Future<Uint8List?> _thumb(String id) async {
    final a = await AssetEntity.fromId(id);
    return a?.thumbnailDataWithSize(const ThumbnailSize(700, 900));
  }

  Future<void> _decide(String b) async {
    final id = items[i]['id'] as String;
    setState(() => i++); // first, so a swiped card leaves the tree at once
    await widget.ledger.setBucket(id, b);
  }

  Future<void> _undo() async {
    final r = items[i - 1];
    await widget.ledger.restore(r['id'] as String, r['bucket'], r['status']);
    setState(() => i--);
  }

  List<Widget> get _actions => [if (i > 0) IconButton(onPressed: _undo, tooltip: 'Undo', icon: const Icon(Icons.undo))];

  Widget _swipeBg(String label, Color color, Alignment side) => Container(
        color: color,
        alignment: side,
        padding: const EdgeInsets.all(24),
        child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 22)),
      );

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (i >= items.length) {
      return Scaffold(appBar: AppBar(title: const Text('Maybes'), actions: _actions), body: const Center(child: Text('All reviewed.')));
    }
    final r = items[i];
    return Scaffold(
      appBar: AppBar(title: Text('Maybe ${i + 1} of ${items.length}'), actions: _actions),
      body: Column(
        children: [
          Expanded(
            child: Dismissible(
              key: ValueKey(r['id']),
              background: _swipeBg('Keep', const Color(0xFF1F5C4A), Alignment.centerLeft),
              secondaryBackground: _swipeBg('Toss', const Color(0xFF8C3B2E), Alignment.centerRight),
              onDismissed: (d) => _decide(d == DismissDirection.startToEnd ? 'keep' : 'toss'),
              child: Container(
                color: const Color(0xFFF6F2EA),
                width: double.infinity,
                height: double.infinity,
                child: FutureBuilder<Uint8List?>(
                  key: ValueKey(r['id']),
                  future: _thumb(r['id'] as String),
                  builder: (_, s) => s.data == null ? const Center(child: CircularProgressIndicator()) : Image.memory(s.data!, fit: BoxFit.contain),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(child: OutlinedButton(onPressed: () => _decide('toss'), child: const Padding(padding: EdgeInsets.all(14), child: Text('Toss')))),
                const SizedBox(width: 12),
                Expanded(child: FilledButton(onPressed: () => _decide('keep'), child: const Padding(padding: EdgeInsets.all(14), child: Text('Keep')))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------- Tossed: hidden, searchable, never deleted ----------
class Tossed extends StatefulWidget {
  final Ledger ledger;
  const Tossed({super.key, required this.ledger});
  @override
  State<Tossed> createState() => _TossedState();
}

class _TossedState extends State<Tossed> {
  List<Map<String, Object?>> rows = [];
  String term = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final asked = term;
    final r = await widget.ledger.db.query('shots',
        where: "bucket='toss' AND text LIKE ?", whereArgs: ['%$asked%'], orderBy: 'created DESC', limit: 100);
    if (mounted && asked == term) setState(() => rows = r);
  }

  Future<void> _open(Map<String, Object?> r) async {
    final a = await AssetEntity.fromId(r['id'] as String);
    final img = await a?.thumbnailDataWithSize(const ThumbnailSize(700, 900));
    if (!mounted) return;
    final keep = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        content: img == null ? const Text('Image no longer on this phone.') : Image.memory(img, fit: BoxFit.contain),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Close')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Keep')),
        ],
      ),
    );
    if (keep == true) {
      await widget.ledger.setBucket(r['id'] as String, 'keep');
      _load();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Tossed')),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              decoration: const InputDecoration(labelText: 'Search text in screenshots', prefixIcon: Icon(Icons.search)),
              onChanged: (v) {
                term = v.trim();
                _load();
              },
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: rows.length,
              itemBuilder: (_, k) => ListTile(
                title: Text(((rows[k]['text'] as String?) ?? '').replaceAll(RegExp(r'\s+'), ' '), maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: () => _open(rows[k]),
              ),
            ),
          ),
        ]),
      );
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
                title: Text('${r['title']}', style: TextStyle(color: dim ? Colors.black45 : null)),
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
