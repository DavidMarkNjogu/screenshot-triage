// The first start after the update changes saved rows, so it is tested on a real SQLite database.
import 'package:flutter_test/flutter_test.dart';
import 'package:screenshot_triage/main.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const code = 'Your code is 482913';
const poster = 'Apply for the bursary by 5 January 2027 https://example.org/a';

void main() {
  late Ledger l;
  Future<Map<String, Object?>?> row(String id) async => (await l.db.query('shots', where: 'id=?', whereArgs: [id])).firstOrNull;
  Future<void> add(String id, String text, String bucket, String status) => l.db.insert('shots', {
        'id': id, 'text': text, 'bucket': bucket, 'status': status, 'reason': 'signals', 'title': 'T $id', 'link': 'L $id', 'action': 'A', 'sha': id, 'dh': 1, 'created': 1, //
      });
  Future<void> restart() async {
    await l.db.close();
    l = Ledger();
    await l.open();
  }

  setUp(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await deleteDatabase('${await getDatabasesPath()}/ledger.db');
    l = Ledger();
    await l.open();
    await l.db.delete('meta', where: "k='private_sweep'"); // as on a phone that has the old version
    await add('auto', code, 'keep', 'auto');
    await add('sent', code, 'keep', 'sent');
    await add('done', code, 'keep', 'done');
    await add('mine', code, 'keep', 'reviewed');
    await add('poster', poster, 'keep', 'auto');
    await add('posterdone', poster, 'keep', 'done');
    await restart();
  });
  tearDown(() => l.db.close());

  test('private text is forgotten, everything else is untouched', () async {
    for (final id in ['auto', 'sent', 'done']) {
      expect((await row(id))!['text'], '', reason: id);
      expect((await row(id))!['bucket'], 'private', reason: id);
    }
    expect((await row('mine'))!['text'], code);
    expect((await row('poster'))!['text'], poster);
    expect((await row('poster'))!['bucket'], 'keep');
  });
  test('a private report entry stays on the phone and is not synced', () async {
    expect((await row('done'))!['title'], 'T done');
    expect((await row('done'))!['status'], 'done');
    expect([for (final r in await l.forSync()) r['id']], ['posterdone']);
  });
  test('a copied batch never holds private text, even from an item kept by hand', () async {
    final (text, _, _) = await l.exportBatch();
    expect(text, contains('bursary'));
    expect(text, isNot(contains('482913')));
  });
  test('"Not private" keeps a report entry and lets the next scan read the others', () async {
    await l.notPrivate('done');
    await l.notPrivate('auto');
    expect((await row('done'))!['title'], 'T done');
    expect([for (final r in await l.forSync()) r['id']], containsAll(['done', 'posterdone']));
    expect(await row('auto'), isNull);
    expect(await l.publicIds(), {'done', 'auto'});
  });
  test('a picture in the bin stays readable, leaves the counts, and can come back', () async {
    final before = (await l.counts())['keep']!;
    await l.setGone(['poster'], true);
    expect((await l.counts())['keep'], before - 1);
    expect((await loadOpps(l)).map((o) => o.id), contains('poster'));
    await l.setGone(['poster'], false);
    expect((await l.counts())['keep'], before);
  });
  test('a version 4 database upgrades and keeps its rows', () async {
    final path = l.db.path;
    await l.db.close();
    await deleteDatabase(path);
    final old = await openDatabase(path, version: 4, onCreate: (d, _) async {
      await d.execute('CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT)');
      await d.execute('CREATE TABLE shots(id TEXT PRIMARY KEY, created INT, size INT, sha TEXT, dh INT, text TEXT, bucket TEXT, score INT, reason TEXT, dup_of TEXT, status TEXT, batch INT, title TEXT, deadline TEXT, link TEXT, action TEXT)');
      await d.insert('shots', {'id': 'old', 'text': poster, 'bucket': 'keep', 'status': 'auto', 'created': 1766900000});
    });
    await old.close();
    l = Ledger();
    await l.open();
    expect((await row('old'))!['text'], poster);
    expect((await l.counts())['keep'], 1);
  });
  test('the clean-up runs once', () async {
    await add('later', code, 'keep', 'auto');
    await restart();
    expect((await row('later'))!['text'], code);
  });
}
