// Finds a half-remembered quote: words in any order, with small spelling slips.
import 'dart:math';

List<String> searchWords(String s) => s.toLowerCase().replaceAll(RegExp(r"['\u2019]"), '').split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)).where((w) => w.isNotEmpty).toList();

/// True when a and b differ by at most [max] edits (swapped neighbours count as one).
bool _near(String a, String b, int max) {
  if ((a.length - b.length).abs() > max) return false;
  var two = <int>[], prev = List<int>.generate(b.length + 1, (j) => j);
  for (var i = 1; i <= a.length; i++) {
    final row = [i, ...List<int>.filled(b.length, 0)];
    for (var j = 1; j <= b.length; j++) {
      row[j] = min(min(row[j - 1] + 1, prev[j] + 1), prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) row[j] = min(row[j], two[j - 2] + 1);
    }
    two = prev;
    prev = row;
    if (row.reduce(min) > max && two.reduce(min) > max) return false;
  }
  return prev[b.length] <= max;
}

/// 0 means no match. Higher is better: exact phrase, then exact words, then near words.
int searchScore(List<String> query, String text) {
  if (query.isEmpty) return 1;
  final words = searchWords(text);
  final joined = words.join(' ');
  if (joined.contains(query.join(' '))) return 1000;
  var score = 0;
  for (final q in query) {
    if (joined.contains(q)) {
      score += 10;
      continue;
    }
    final slips = q.length >= 8 ? 2 : (q.length >= 4 ? 1 : 0);
    if (slips == 0 || !words.any((w) => _near(q, w, slips))) return 0;
    score += 5;
  }
  return score;
}
