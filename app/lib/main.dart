import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:photo_manager/photo_manager.dart';
import 'package:sqflite/sqflite.dart';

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
      version: 1,
      onCreate: (d, _) => d.execute(
          'CREATE TABLE shots(id TEXT PRIMARY KEY, created INT, size INT, sha TEXT, dh INT, text TEXT, bucket TEXT, score INT, reason TEXT, dup_of TEXT, status TEXT)'),
    );
  }

  Future<Map<String, int>> counts() async {
    final r = await db.rawQuery('SELECT bucket, COUNT(*) c FROM shots GROUP BY bucket');
    return {for (final x in r) x['bucket'] as String: x['c'] as int};
  }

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
  int inLedger = 0, device = 0, processed = 0;
  bool ready = false, scanning = false;
  String? msg;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await ledger.open();
    await _refresh();
    setState(() => ready = true);
  }

  Future<void> _refresh() async {
    c = await ledger.counts();
    inLedger = await ledger.total();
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
    final paths = await PhotoManager.getAssetPathList(type: RequestType.image);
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

    for (final p in shots) {
      final n = await p.assetCountAsync;
      for (var page = 0; page * 200 < n; page++) {
        for (final a in await p.getAssetListPaged(page: page, size: 200)) {
          if (known.contains(a.id)) continue; // already tracked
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
                final f = await a.file;
                var text = '';
                if (f != null) {
                  final res = await ocr.processImage(InputImage.fromFile(f));
                  text = res.text;
                }
                final tok = _tokens(text);
                String? dupOf;
                if (dh != null) {
                  for (final k in kept) {
                    if (k.dh != null && _hamming(k.dh!, dh) <= 4 && _jaccard(k.tok, tok) >= 0.8) {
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
                    ..['bucket'] = r.bucket
                    ..['score'] = r.score
                    ..['reason'] = r.reason;
                  shaSeen[sha] = a.id;
                  kept.add((id: a.id, dh: dh, tok: tok));
                }
              }
            }
          } catch (_) {
            row['reason'] = 'unreadable';
          }
          batch.insert('shots', row, conflictAlgorithm: ConflictAlgorithm.ignore);
          if (processed % 25 == 0) {
            await batch.commit(noResult: true); // progress saved every 25
            batch = ledger.db.batch();
            await _refresh();
            await Future<void>.delayed(Duration.zero);
          }
        }
      }
    }
    await batch.commit(noResult: true);
    await ocr.close();
    await _refresh();
    setState(() => scanning = false);
  }

  @override
  Widget build(BuildContext context) {
    final head = GoogleFonts.fraunces(fontSize: 34, fontWeight: FontWeight.w600, color: const Color(0xFF16231E));
    final newCount = scanning ? (device - inLedger).clamp(0, 1 << 30) : null;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Screenshot\nTriage', style: head),
              const SizedBox(height: 8),
              const Text('Scans only your Screenshots folder. Nothing leaves this phone.'),
              const SizedBox(height: 28),
              if (ready) ...[
                _row('Tracked in ledger', '$inLedger'),
                if (newCount != null) _row('New this scan', '$processed / $newCount'),
                const Divider(height: 28),
                _row('Keep', '${c['keep'] ?? 0}', big: true),
                _row('Maybe (your eye)', '${c['maybe'] ?? 0}'),
                _row('Toss', '${c['toss'] ?? 0}'),
                _row('Duplicates', '${c['dup'] ?? 0}'),
                if (scanning) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
              ],
              if (msg != null) Text(msg!),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: (scanning || !ready) ? null : _scan,
                  child: const Padding(padding: EdgeInsets.all(14), child: Text('Scan new screenshots')),
                ),
              ),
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
