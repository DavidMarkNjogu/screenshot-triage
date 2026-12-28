import 'package:flutter_test/flutter_test.dart';
import 'package:screenshot_triage/cleanup.dart';

final now = DateTime(2026, 12, 28);
Shot row(String id, String bucket, {String text = 'just a joke here', String status = 'auto', String reason = 'no signals', String? of, int? gone}) =>
    {'id': id, 'sha': 'sha-$id', 'bucket': bucket, 'text': text, 'status': status, 'reason': reason, 'dup_of': of, 'gone': gone, 'created': DateTime(2026, 11, 2).millisecondsSinceEpoch ~/ 1000, 'size': 1};
Map<String, List<String>> piles(List<Shot> rows, {Map<String, String> marks = const {}, Set<String> laptop = const {}}) =>
    {for (final p in cleanupPiles(rows, marks, now, onLaptop: laptop)) if (p.rows.isNotEmpty) p.title: [for (final r in p.rows) r['id'] as String]};

void main() {
  test('a copy is offered only while its original is still on the phone', () {
    expect(piles([row('a', 'keep'), row('b', 'dup', reason: 'exact', of: 'a')]), {'Exact copies': ['b']});
    expect(piles([row('a', 'keep', gone: 1), row('b', 'dup', reason: 'exact', of: 'a')]), isEmpty);
    expect(piles([row('b', 'dup', reason: 'exact', of: 'missing')]), isEmpty);
    expect(piles([row('b', 'dup', reason: 'near', of: 'c'), row('c', 'dup', reason: 'near', of: 'b')]), isEmpty);
  });
  test('private, saved, applied and failed reads are never offered', () {
    final rows = [row('p', 'private'), row('s', 'toss', status: 'reviewed'), row('d', 'toss', status: 'reviewed'), row('e', 'toss', reason: 'ocr error: x'), row('u', 'toss', reason: 'unreadable')];
    expect(piles(rows, marks: {'s': 'saved', 'd': 'applied'}, laptop: {'sha-p'}), isEmpty);
  });
  test('your own tosses are kept apart from guesses, and guesses with a link or date are not offered', () {
    expect(piles([row('m', 'toss', status: 'reviewed'), row('g', 'toss'), row('l', 'toss', text: 'see https://example.org now')]), {'Tossed by you': ['m'], 'Probably junk': ['g']});
  });
  test('only deadlines more than a week old count as passed', () {
    final old = row('o', 'keep', text: 'Bursary. Apply by 10 November 2026');
    final fresh = row('f', 'keep', text: 'Bursary. Apply by 25 December 2026');
    final open = row('n', 'keep', text: 'Bursary. Apply by 5 January 2027');
    expect(piles([old, fresh, open]), {'Deadline has passed': ['o']});
  });
  test('an opening date, an old year or a later date never means the deadline has passed', () {
    for (final t in [
      'Bursary. Applications open 1 November 2026. Apply now',
      'Founded 12 March 2019. Apply for the internship',
      'Early bird closes 5 November 2026. Hackathon 20 February 2027',
    ]) {
      expect(piles([row('x', 'keep', text: t)]), isEmpty, reason: t);
    }
  });
  test('look-alikes with a different code, amount or link are not called the same', () {
    Map<String, List<String>> pair(String a, String b) => piles([row('a', 'keep', text: a), row('b', 'dup', reason: 'near', of: 'a', text: b)]);
    expect(pair('10:14 80% Design notes', '10:15 79% Design notes'), {'Nearly the same': ['b']});
    expect(pair('Ticket AB12 gate four', 'Ticket AB13 gate four'), isEmpty);
    expect(pair('Fee 500 at example.org/a', 'Fee 500 at example.org/b'), isEmpty);
  });
  test('only exact copies and your own tosses are picked for you', () {
    expect([for (final p in cleanupPiles([], {}, now)) if (p.ticked) p.title], ['Exact copies', 'Tossed by you']);
  });
  test('kept ones need a laptop copy, and that pile asks the laptop again', () {
    expect(piles([row('k', 'keep'), row('x', 'keep')], laptop: {'sha-k'}), {'Kept and copied to the laptop': ['k']});
    expect(cleanupPiles([], {}, now).singleWhere((p) => p.title.startsWith('Kept')).needsLaptop, isTrue);
  });
  test('ten similar tosses teach the app, but never toss a link', () {
    final taps = [
      for (var k = 0; k < 10; k++) row('t$k', 'toss', text: 'crypto trading signals group apply now profit'),
      for (var k = 0; k < 6; k++) row('k$k', 'keep', text: 'design reference layout palette typography'),
    ];
    final t = Taste(taps);
    const spam = 'crypto trading signals apply https://example.org profit deadline 5 Jan 2027';
    expect(Taste([]).judge(spam).bucket, 'keep');
    expect(t.judge(spam).bucket, 'maybe');
    expect(t.judge('crypto trading signals profit https://example.org').bucket, 'maybe');
    expect(t.judge('design reference layout palette 5 Jan').bucket, 'keep');
    expect(Taste(taps.take(9)).ready, isFalse);
  });
}
