import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image/image.dart' as img;
import 'package:photo_manager/photo_manager.dart';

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

class Counts {
  int scanned = 0, exactDupes = 0, nearDupes = 0, unreadable = 0;
  int get unique => scanned - exactDupes - nearDupes - unreadable;
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final counts = Counts();
  bool scanning = false, done = false;
  int total = 0;
  String? msg;

  // 64-bit difference hash from a small thumbnail.
  int _dhash(img.Image src) {
    final g = img.grayscale(img.copyResize(src, width: 9, height: 8, interpolation: img.Interpolation.average));
    var h = 0;
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        final l = g.getPixel(x, y).r;
        final r = g.getPixel(x + 1, y).r;
        h = (h << 1) | (l > r ? 1 : 0);
      }
    }
    return h;
  }

  int _hamming(int a, int b) {
    var v = a ^ b, c = 0;
    while (v != 0) {
      v &= v - 1;
      c++;
    }
    return c;
  }

  Future<void> _scan() async {
    setState(() {
      scanning = true;
      done = false;
      msg = null;
      counts
        ..scanned = 0
        ..exactDupes = 0
        ..nearDupes = 0
        ..unreadable = 0;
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
    setState(() => total = t);

    final seenSha = <String>{};
    final keptHashes = <int>[];
    for (final p in shots) {
      final n = await p.assetCountAsync;
      for (var page = 0; page * 200 < n; page++) {
        final assets = await p.getAssetListPaged(page: page, size: 200);
        for (final a in assets) {
          counts.scanned++;
          final bytes = await a.originBytes;
          if (bytes == null) {
            counts.unreadable++;
            continue;
          }
          final sha = sha1.convert(bytes).toString();
          if (!seenSha.add(sha)) {
            counts.exactDupes++;
            continue;
          }
          final thumb = await a.thumbnailDataWithSize(const ThumbnailSize(64, 64));
          final im = thumb == null ? null : img.decodeImage(thumb);
          if (im != null) {
            final h = _dhash(im);
            if (keptHashes.any((k) => _hamming(k, h) <= 3)) {
              counts.nearDupes++;
              continue;
            }
            keptHashes.add(h);
          }
          if (counts.scanned % 25 == 0) {
            setState(() {});
            await Future<void>.delayed(Duration.zero);
          }
        }
      }
    }
    setState(() {
      scanning = false;
      done = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final head = GoogleFonts.fraunces(fontSize: 34, fontWeight: FontWeight.w600, color: const Color(0xFF16231E));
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
              if (scanning || done) ...[
                _row('Scanned', scanning ? '${counts.scanned} / $total' : '${counts.scanned}'),
                _row('Exact duplicates', '${counts.exactDupes}'),
                _row('Near duplicates', '${counts.nearDupes}'),
                _row('Unreadable', '${counts.unreadable}'),
                const Divider(height: 32),
                _row('Unique', '${counts.unique}', big: true),
                if (scanning) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
              ],
              if (msg != null) Text(msg!),
              const Spacer(),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: scanning ? null : _scan,
                  child: Padding(padding: const EdgeInsets.all(14), child: Text(done ? 'Scan again' : 'Scan screenshots')),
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
