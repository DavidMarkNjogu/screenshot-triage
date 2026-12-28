import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:screenshot_triage/logic.dart';

void main() {
  final cases = jsonDecode(File('test/shared-cases.json').readAsStringSync()) as Map<String, dynamic>;
  List<List<dynamic>> of(String k) => (cases[k] as List).cast<List<dynamic>>();

  for (final c in of('deadlines')) {
    test('deadline: ${c[0]}', () {
      final d = findDeadline(c[0] as String, DateTime.parse(c[1] as String), now: DateTime.parse(c[2] as String));
      expect(d?.toString().substring(0, 10), c[3]);
    });
  }
  for (final c in of('private')) {
    test('private: ${c[0]}', () => expect(privateReason(c[0] as String), c[1]));
  }
  for (final c in of('warnings')) {
    test('warnings: ${c[0]}', () => expect(warnings(c[0] as String), c[1]));
  }
  for (final c in of('commentWords')) {
    test('comment word: ${c[0]}', () => expect(commentWord(c[0] as String), c[1]));
  }

  test('a screenshot taken late in the day still counts that day', () {
    expect(findDeadline('closes tonight', DateTime(2026, 12, 28, 23, 59), now: DateTime(2026, 12, 28, 23, 59)), DateTime(2026, 12, 28));
  });
  test('sorting works as before', () {
    expect(triage('ok').bucket, 'toss');
    expect(triage('Apply for the bursary by 5 Jan').bucket, 'keep');
    expect(triage('Dinner costs Ksh 500 tonight').bucket, 'maybe');
    expect(triage('Just a funny picture of a cat').bucket, 'toss');
  });
  test('bulk toss protects links, dates, amounts and failed reads', () {
    for (final t in ['see https://example.org', 'send CV to hr@firm.co.ke', 'join t.me/openings', 'on 5/1/2027', 'Ksh 500', 'your ticket']) {
      expect(isProtected({'text': t}), isTrue, reason: t);
    }
    expect(isProtected({'text': '', 'reason': 'ocr error: x'}), isTrue);
    expect(isProtected({'text': 'just a joke'}), isFalse);
  });
}
