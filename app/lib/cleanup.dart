// What is worth clearing, and what the taps teach. Plain Dart: nothing here can remove a file.
import 'dart:math';

import 'logic.dart';

typedef Shot = Map<String, Object?>;
/// `ticked`: safe enough to be picked for you. The other piles start with nothing picked.
typedef Pile = ({String title, String why, List<Shot> rows, bool needsLaptop, bool ticked});

/// Sorts screenshots that could go into piles. Each one appears once. Anything already in the bin,
/// anything private, and anything you marked Saved or Applied is left out.
List<Pile> cleanupPiles(List<Shot> all, Map<String, String> marks, DateTime now, {Set<String> onLaptop = const {}}) {
  final rows = [for (final r in all) if (r['gone'] == null) r];
  final here = {for (final r in rows) r['id'] as String: r};
  final copies = <Shot>[], near = <Shot>[], mine = <Shot>[], guessed = <Shot>[], expired = <Shot>[], copied = <Shot>[];
  final lately = DateTime(now.year, now.month, now.day - 7);
  for (final r in rows) {
    final mark = marks[r['id']] ?? '';
    final text = (r['text'] as String?) ?? '';
    if (r['bucket'] == 'private' || mark == 'saved' || mark == 'applied') continue;
    if (r['bucket'] == 'dup') {
      final first = here[r['dup_of']];
      if (first == null || first['bucket'] == 'dup') continue; // never clear a copy whose original is not here
      if (r['reason'] == 'exact') {
        copies.add(r);
      } else if (facts(text) == facts((first['text'] as String?) ?? '')) {
        near.add(r);
      }
    } else if (r['bucket'] == 'toss') {
      if (r['status'] != 'auto') {
        mine.add(r);
      } else if (!isProtected(r) && r['reason'] != 'unreadable') {
        guessed.add(r);
      }
    } else if (r['bucket'] == 'keep' || r['bucket'] == 'maybe') {
      final shotAt = DateTime.fromMillisecondsSinceEpoch(((r['created'] as int?) ?? 0) * 1000);
      final due = DateTime.tryParse('${r['deadline']}') ?? (opportunityWords.hasMatch(text) ? passedDeadline(text, shotAt, now) : null);
      if (due != null && due.isBefore(lately)) {
        expired.add(r);
      } else if (onLaptop.contains(r['sha'])) {
        copied.add(r);
      }
    }
  }
  return [
    (title: 'Exact copies', why: 'The same picture is still here once.', rows: copies, needsLaptop: false, ticked: true),
    (title: 'Tossed by you', why: 'You already said no to these.', rows: mine, needsLaptop: false, ticked: true),
    (title: 'Nearly the same', why: 'Looks and reads almost like another one that stays.', rows: near, needsLaptop: false, ticked: false),
    (title: 'Deadline has passed', why: 'The date in the picture was over a week ago.', rows: expired, needsLaptop: false, ticked: false),
    (title: 'Kept and copied to the laptop', why: 'The laptop copy is checked again first. The text stays searchable here.', rows: copied, needsLaptop: true, ticked: false),
    (title: 'Probably junk', why: 'The app found nothing useful. Look through these.', rows: guessed, needsLaptop: false, ticked: false),
  ];
}

/// Learns from Keep and Toss taps which words go with which. Small, offline, and it can only
/// move something to Keep or to Maybe or Toss: it never clears anything.
class Taste {
  final _words = <String, List<int>>{};
  int keeps = 0, tosses = 0;

  static Set<String> words(String t) => t.toLowerCase().split(RegExp(r'[^a-z0-9]+')).where((w) => w.length > 2 && !RegExp(r'^\d+$').hasMatch(w)).toSet();

  Taste(Iterable<Shot> rows) {
    for (final r in rows) {
      final keep = r['bucket'] == 'keep';
      if (!keep && r['bucket'] != 'toss') continue;
      final seen = words((r['text'] as String?) ?? '');
      if (seen.isEmpty) continue;
      keep ? keeps++ : tosses++;
      for (final w in seen) {
        (_words[w] ??= [0, 0])[keep ? 0 : 1]++;
      }
    }
  }

  bool get ready => keeps >= 5 && tosses >= 5;

  /// How likely you are to keep this, 0 to 1. Null until there are enough taps or familiar words.
  double? keepChance(String text) {
    if (!ready) return null;
    var s = 0.0, known = 0;
    for (final w in words(text)) {
      final n = _words[w];
      if (n == null || n[0] + n[1] < 2) continue;
      known++;
      s += log((n[0] + 1) / (keeps + 2)) - log((n[1] + 1) / (tosses + 2));
    }
    return known < 3 ? null : 1 / (1 + exp(-s));
  }

  /// The rules decide first. Your taps can move the answer, but never toss something with a link, date or amount.
  ({String bucket, int score, String reason}) judge(String text) {
    final r = triage(text);
    final p = keepChance(text);
    if (p == null) return r;
    if (p > 0.9 && r.bucket == 'maybe') return (bucket: 'keep', score: r.score, reason: 'like ones you kept');
    if (p < 0.1 && r.bucket == 'keep') return (bucket: 'maybe', score: r.score, reason: 'like ones you tossed');
    if (p < 0.1 && r.bucket == 'maybe' && !isProtected({'text': text})) return (bucket: 'toss', score: r.score, reason: 'like ones you tossed');
    return r;
  }
}
