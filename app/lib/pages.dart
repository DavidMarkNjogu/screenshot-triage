// The Clean up and Laptop screens.
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:sqflite/sqflite.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'cleanup.dart';
import 'laptop.dart';
import 'logic.dart';
import 'main.dart';

const _atOnce = 300; // Android asks once for each group this size

String sizeOf(Iterable<Shot> rows) {
  final mb = rows.fold<int>(0, (n, r) => n + ((r['size'] as int?) ?? 0)) / 1e6;
  return mb >= 1000 ? '${(mb / 1000).toStringAsFixed(1)} GB' : '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
}

void _say(BuildContext c, String m, {SnackBarAction? action}) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m), action: action, duration: Duration(seconds: action == null ? 4 : 10)));

class Cleanup extends StatefulWidget {
  final Ledger ledger;
  const Cleanup({super.key, required this.ledger});
  @override
  State<Cleanup> createState() => _CleanupState();
}

class _CleanupState extends State<Cleanup> {
  List<Pile>? piles;
  String freed = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final l = widget.ledger;
    final p = cleanupPiles(await l.db.query('shots', orderBy: 'created DESC'), await l.marks(), DateTime.now(), onLaptop: await l.copied());
    final gone = await l.db.query('shots', columns: ['size'], where: 'gone IS NOT NULL');
    if (mounted) {
      setState(() {
        piles = p;
        freed = gone.isEmpty ? '' : '${gone.length} moved to the bin so far, ${sizeOf(gone)}.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Clean up')),
        body: piles == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.all(16), children: [
                const Text('You choose, then Android asks you to confirm. Pictures go to the bin, where Android keeps them for 30 days. Space is freed when the bin is emptied.'),
                if (freed.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(freed)),
                const SizedBox(height: 8),
                for (final p in piles!)
                  Card(
                    child: ListTile(
                      enabled: p.rows.isNotEmpty,
                      title: Text(p.title),
                      subtitle: Text(p.rows.isEmpty ? 'Nothing here.' : p.why),
                      trailing: Text(p.rows.isEmpty ? '0' : '${p.rows.length}\n${sizeOf(p.rows)}', textAlign: TextAlign.right),
                      onTap: p.rows.isEmpty
                          ? null
                          : () async {
                              await Navigator.push(context, MaterialPageRoute(builder: (_) => PileView(ledger: widget.ledger, pile: p)));
                              _load();
                            },
                    ),
                  ),
              ]),
      );
}

class PileView extends StatefulWidget {
  final Ledger ledger;
  final Pile pile;
  const PileView({super.key, required this.ledger, required this.pile});
  @override
  State<PileView> createState() => _PileViewState();
}

class _PileViewState extends State<PileView> {
  late List<Shot> rows = widget.pile.rows;
  late Set<String> picked = !widget.pile.ticked ? {} : {for (final r in rows.take(_atOnce)) r['id'] as String};
  bool busy = false;

  Future<void> _bin() async {
    setState(() => busy = true);
    _same.clear();
    try {
      var ids = picked.toList();
      final asked = ids.length;
      final l = widget.ledger;
      final byId = {for (final r in rows) r['id'] as String: r};
      if (widget.pile.needsLaptop) {
        final laptop = await l.laptop();
        if (laptop == null) throw LaptopError('Connect the laptop first.');
        final ok = await laptop.check({for (final id in ids) byId[id]!['sha'] as String});
        ids = [for (final id in ids) if (ok.contains(byId[id]!['sha'])) id];
      }
      final assets = <AssetEntity>[];
      for (final id in ids) {
        // The picture must still be the one that was scanned, and so must the one that stays.
        final row = byId[id]!;
        if (row['bucket'] == 'dup' && !await _unchanged(row['dup_of'] as String)) continue;
        if (await _shaNow(id) != row['sha']) continue;
        final a = await AssetEntity.fromId(id);
        if (a != null) assets.add(a);
      }
      if (assets.isEmpty) {
        if (mounted) _say(context, 'Nothing was moved. The other copy could not be confirmed, or the pictures are already gone.');
        return;
      }
      final done = await PhotoManager.editor.android.moveToTrash(assets);
      await l.setGone(done, true);
      if (!mounted) return;
      setState(() {
        rows = [for (final r in rows) if (!done.contains(r['id'])) r];
        picked = {};
      });
      if (done.isEmpty) return _say(context, 'Nothing was moved.');
      final skipped = asked - done.length;
      _say(
        context,
        '${done.length} moved to the bin.${skipped > 0 ? ' $skipped left alone.' : ''}',
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            final back = await PhotoManager.editor.android.restoreFromTrash([for (final a in assets) if (done.contains(a.id)) a]);
            await l.setGone(back, false);
          },
        ),
      );
    } on LaptopError catch (e) {
      if (mounted) _say(context, '$e Nothing was moved.');
    } catch (_) {
      if (mounted) _say(context, 'This phone could not move them to the bin. It needs Android 11 or newer. Nothing was deleted.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<String?> _shaNow(String id) async {
    final a = await AssetEntity.fromId(id);
    if (a == null || !await a.exists) return null;
    final bytes = await a.originBytes;
    return bytes == null ? null : sha1.convert(bytes).toString();
  }

  final _same = <String, bool>{};
  Future<bool> _unchanged(String id) async {
    final r = await widget.ledger.db.query('shots', columns: ['sha'], where: 'id=? AND gone IS NULL', whereArgs: [id]);
    return _same[id] ??= r.isNotEmpty && await _shaNow(id) == r.first['sha'];
  }

  @override
  Widget build(BuildContext context) {
    final chosen = [for (final r in rows) if (picked.contains(r['id'])) r];
    return Scaffold(
      appBar: AppBar(title: Text(widget.pile.title), actions: [
        TextButton(
          onPressed: busy ? null : () => setState(() => picked = picked.isEmpty ? {for (final r in rows.take(_atOnce)) r['id'] as String} : {}),
          child: Text(picked.isEmpty ? (rows.length > _atOnce ? 'Pick $_atOnce' : 'Pick all') : 'Pick none'),
        ),
      ]),
      body: Column(children: [
        const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Tap to pick or leave out. Hold to look closer.')),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, childAspectRatio: 0.6, crossAxisSpacing: 6, mainAxisSpacing: 6),
            itemCount: rows.length,
            itemBuilder: (_, k) {
              final id = rows[k]['id'] as String;
              final on = picked.contains(id);
              return Semantics(
                button: true,
                selected: on,
                label: 'Screenshot ${k + 1}',
                child: GestureDetector(
                  onTap: busy ? null : () => setState(() => on ? picked.remove(id) : (picked.length < _atOnce ? picked.add(id) : null)),
                  onLongPress: () => Navigator.push(context, MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(), body: InteractiveViewer(child: Center(child: shot(id)))))),
                  child: Stack(fit: StackFit.expand, children: [
                    shot(id, fit: BoxFit.cover, w: 240, h: 400),
                    if (on) Container(decoration: BoxDecoration(border: Border.all(color: kRed, width: 4), color: kRed.withAlpha(50))),
                    if (on) const Align(alignment: Alignment.topRight, child: Padding(padding: EdgeInsets.all(8), child: Icon(Icons.delete_outline, color: Colors.white))),
                  ]),
                ),
              );
            },
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: kRed, foregroundColor: Colors.white, padding: const EdgeInsets.all(14)),
                onPressed: busy || chosen.isEmpty ? null : _bin,
                child: Text(busy ? 'Checking...' : 'Move ${chosen.length} to the bin (${sizeOf(chosen)})'),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Copies kept screenshots to the laptop, sends the list, and fetches saved links. Returns what happened.
Future<String> copyToLaptop(Ledger l, Laptop laptop, {void Function(int, int)? progress}) async {
  final public = await l.publicIds();
  bool unread(Map<String, Object?> r) => ((r['text'] as String?) ?? '').trim().isEmpty || '${r['reason']}'.contains('error');
  var blank = 0;
  final rows = [
    for (final r in await l.q("bucket='keep' AND gone IS NULL AND sha != ''", order: 'created DESC'))
      if (public.contains(r['id']) || privateReason((r['text'] as String?) ?? '') == null)
        // With no text there is no way to tell whether it is private, so it stays on the phone.
        if (!unread(r)) r else if (blank++ < 0) r,
  ];
  final have = await laptop.have({for (final r in rows) r['sha'] as String});
  final todo = [for (final r in rows) if (!have.contains(r['sha'])) r];
  var sent = 0, skipped = 0, k = 0;
  for (final r in todo) {
    progress?.call(++k, todo.length);
    final bytes = await (await AssetEntity.fromId(r['id'] as String))?.originBytes;
    final sha = r['sha'] as String;
    if (bytes == null || sha1.convert(bytes).toString() != sha) {
      skipped++; // removed or edited since it was scanned
      continue;
    }
    if (await laptop.send(bytes, sha: sha, bucket: 'keep', created: (r['created'] as int?) ?? 0)) {
      have.add(sha);
      sent++;
    }
  }
  await l.setCopied(have);
  final shaOf = {for (final r in rows) r['id'] as String: r['sha'] as String};
  // A picture you kept by hand can still be private, and its title comes from its text.
  final private = {
    for (final r in await l.q("text != ''"))
      if (!public.contains(r['id']) && privateReason(r['text'] as String) != null) r['id'] as String,
  };
  final items = [
    for (final o in await loadOpps(l))
      if (o.mark != 'dismissed' && !o.id.startsWith('link:') && !private.contains(o.id))
        {'title': o.title, 'due': o.due?.toString().substring(0, 10), 'link': o.link, 'warnings': o.warn.join(', '), 'mark': o.mark, 'bucket': 'keep', 'sha': shaOf[o.id]},
  ];
  final gone = await l.db.query('shots', columns: ['sha'], where: "gone IS NOT NULL AND sha != '' AND bucket != 'dup'");
  final note = await laptop.list(items, [for (final r in gone) r['sha'] as String]);
  final links = await laptop.links();
  await l.db.transaction((t) async {
    await t.delete('links');
    for (final x in links) {
      await t.insert('links', {'url': x['url'], 'title': x['title'], 'due': x['due'], 'comment': x['comment'], 'warnings': (x['warnings'] as List? ?? []).join(', ')}, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  });
  return '$sent copied and checked, ${have.length} on the laptop.${skipped > 0 ? ' $skipped changed since the last scan and were left out.' : ''}${blank > 0 ? ' $blank have no readable text, so they stay here in case they are private.' : ''}${note.isEmpty ? '' : ' $note'}${links.isEmpty ? '' : ' ${links.length} saved links added to Closing soon.'}';
}

class LaptopPage extends StatefulWidget {
  final Ledger ledger;
  const LaptopPage({super.key, required this.ledger});
  @override
  State<LaptopPage> createState() => _LaptopPageState();
}

class _LaptopPageState extends State<LaptopPage> {
  final address = TextEditingController(), code = TextEditingController();
  Laptop? laptop;
  bool busy = false;
  String msg = '';

  @override
  void initState() {
    super.initState();
    widget.ledger.laptop().then((l) {
      if (!mounted) return;
      setState(() => laptop = l);
      address.text = l?.address ?? '';
    });
  }

  @override
  void dispose() {
    address.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> _go(Future<String> Function() work) async {
    setState(() {
      busy = true;
      msg = '';
    });
    WakelockPlus.enable();
    String m;
    try {
      m = await work();
    } on LaptopError catch (e) {
      m = '$e';
    } catch (_) {
      m = 'Something went wrong. Nothing was removed from this phone. Try again.';
    }
    WakelockPlus.disable();
    if (mounted) {
      setState(() {
        busy = false;
        msg = m;
      });
    }
  }

  String get _address {
    final a = address.text.trim().replaceFirst(RegExp(r'^https?://'), '');
    return a.contains(':') ? a : '$a:8765';
  }

  Future<String> _connect() async {
    final l = await Laptop.pair(_address, code.text);
    await widget.ledger.setLaptop(l);
    code.clear();
    if (mounted) setState(() => laptop = l);
    return 'Connected.';
  }

  Future<String> _copy() async {
    // Wi-Fi often gives the laptop a new address. The remembered certificate still proves it is the same one.
    final l = Laptop(_address, laptop!.fingerprint, laptop!.token);
    final m = await copyToLaptop(widget.ledger, l, progress: (k, n) {
      if (mounted) setState(() => msg = 'Copying $k of $n');
    });
    await widget.ledger.setLaptop(l);
    return m;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Laptop')),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          Text(laptop == null
              ? 'Open the laptop program, then type the address and code it shows. Both must be on the same Wi-Fi.'
              : 'Copies the screenshots you keep straight to your laptop over Wi-Fi. Private ones are never copied. Nothing is removed from this phone.'),
          const SizedBox(height: 16),
          TextField(controller: address, decoration: const InputDecoration(labelText: 'Address', hintText: '192.168.1.5:8765'), autocorrect: false),
          if (laptop == null) TextField(controller: code, decoration: const InputDecoration(labelText: 'Code'), autocorrect: false),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: busy ? null : () => _go(laptop == null ? _connect : _copy),
            child: Padding(padding: const EdgeInsets.all(12), child: Text(laptop == null ? 'Connect' : 'Copy to laptop')),
          ),
          if (laptop != null)
            TextButton(
              onPressed: busy
                  ? null
                  : () async {
                      await widget.ledger.setLaptop(null);
                      if (mounted) setState(() => laptop = null);
                    },
              child: const Text('Forget this laptop'),
            ),
          if (busy) const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: LinearProgressIndicator()),
          if (msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 16), child: Text(msg)),
        ]),
      );
}
