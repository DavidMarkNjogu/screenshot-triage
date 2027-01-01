import 'package:flutter_test/flutter_test.dart';
import 'package:screenshot_triage/search.dart';

void main() {
  const quote = "Don't watch the clock;\ndo what it does. Keep going.";
  int score(String q) => searchScore(searchWords(q), quote);

  test('exact phrase ranks first', () => expect(score('watch the clock'), 1000));
  test('any order', () => expect(score('going clock'), greaterThan(0)));
  test('spelling slips', () => expect(score('wacth the clock'), greaterThan(0)));
  test('apostrophes do not matter', () => expect(score('dont watch'), greaterThan(0)));
  test('every word must be there', () => expect(score('clock elephant'), 0));
}
