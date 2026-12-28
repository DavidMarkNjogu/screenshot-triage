// The judgement rules: triage, deadlines, private text, warning signs. No Flutter here, so they are easy to test.
// The social-link-aggregator project has the same rules in JavaScript (src/text.mjs).
// Both must pass test/shared-cases.json. Change a rule in both places.
import 'dart:math';

RegExp _re(String s) => RegExp(s, caseSensitive: false);

final opportunityWords = _re(r'scholarship|bursary|fellowship|grant|stipend|internship|hackathon|competition|challenge|apply|application|deadline|closing date|register|registration|opportunit|fully funded|vacanc|job|hiring|recruit|call for');
final _money = _re(r'\b(ksh|kes|usd|\$|eur|gbp)\s?\d|\d[\d,]*\s?(ksh|kes|usd)\b');
final _wordDate = _re(r'\b\d{1,2}(st|nd|rd|th)?\s(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*|\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s\d{1,2}');

// ---------- Free triage rules (no AI) ----------
final _rules = <RegExp, int>{
  opportunityWords: 2,
  _money: 1,
  _re(r'https?://|www\.|\.com|\.org|\.ac\.ke|bit\.ly'): 1,
  _wordDate: 1,
  RegExp(r'[\w.]+@[\w.]+\.\w+'): 1,
};

({String bucket, int score, String reason}) triage(String text) {
  final t = text.trim();
  if (t.length < 15) return (bucket: 'toss', score: 0, reason: 'little text');
  var s = 0;
  _rules.forEach((re, w) {
    if (re.hasMatch(t)) s += w;
  });
  return (bucket: s >= 3 ? 'keep' : (s >= 1 ? 'maybe' : 'toss'), score: s, reason: s == 0 ? 'no signals' : 'signals');
}

// Bulk toss never touches these: opportunities, links, dates, amounts, codes, failed reads.
final _protect = <RegExp>[
  opportunityWords,
  _money,
  _wordDate,
  _re(r'https?://|www\.|bit\.ly|forms\.gle'),
  RegExp(r'\b\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}\b'),
  _re(r'\b(code|otp|pin|voucher|ticket|ref|reference)\b'),
  RegExp(r'\b(?=[A-Z0-9]*[0-9])(?=[A-Z0-9]*[A-Z])[A-Z0-9]{10}\b'),
];

bool isProtected(Map<String, Object?> r) {
  final t = (r['text'] as String?) ?? '';
  return ((r['reason'] as String?) ?? '').contains('error') || _protect.any((re) => re.hasMatch(t));
}

// ---------- Private text: read, recognised, then forgotten ----------
final _private = <String, RegExp>{
  'payment message': _re(r'\b(?=[A-Z0-9]*\d)[A-Z][A-Z0-9]{9}\s+confirmed\b|\bm-?pesa balance\b|\bfuliza\b|\btransaction cost\b|\b(?:available|account) balance\b'),
  'one-time code': _re(r'\b(?:otp|(?:one[- ]time|verification|security|login|confirmation|recovery)\s+(?:code|password|pin)s?)\b[^\n]{0,40}\b\d{4,8}\b|\b\d{4,8}\b\s+is\s+your\b[^\n]{0,40}\b(?:code|otp|pin)\b'),
  'ID or card number': _re(r'\b(?:national id|id no|id number|identity card|passport no|passport number|kra pin)\b[^\n]{0,15}\d{6,}|\b(?:\d{4}[ -]){3}\d{4}\b'),
  'password': _re(r'\bpassword\s*[:=]\s*\S+'),
};
final _chat = _re(r'\blast seen (?:today|yesterday|at|on|recently)\b|\btype a message\b|\bmessages and calls are end-to-end encrypted\b');

/// Why this text must stay out of the ledger, or null. A chat about an opportunity is allowed.
String? privateReason(String text) {
  for (final e in _private.entries) {
    if (e.value.hasMatch(text)) return e.key;
  }
  return _chat.hasMatch(text) && !opportunityWords.hasMatch(text) ? 'chat' : null;
}

// ---------- Warning signs ----------
final _noFee = _re(r'\b(?:no|without(?: any)?|zero|free of)\s+(?:\w+\s+)?fees?\b|\bfees?\s+(?:is|are)?\s*(?:waived|covered|not required)\b');
final _fee = _re(r'\b(?:application|registration|processing|admin(?:istration)?|commitment|visa|service)\s+fees?\b|\bnon-?refundable\b|\bpay\s+(?:a\s+)?(?:fee|deposit|ksh|kes|usd|\$)');
final _shortLink = _re(r'(?<![\w.])(?:bit\.ly|tinyurl\.com|t\.co|cutt\.ly|rb\.gy|shorturl\.at|is\.gd|ow\.ly|wa\.link)/');
final _comment = RegExp('\\b(?:comment|type|drop)\\s+(?:the\\s+word\\s+|below\\s+)?["\'\u201c\u2018]?([A-Z][A-Z0-9]{1,19}|(?<=["\'\u201c\u2018])[A-Za-z][A-Za-z0-9 ]{1,24}(?=["\'\u201d\u2019]))["\'\u201d\u2019]?');

/// The word a creator wants commented before sending the link, or null.
String? commentWord(String text) {
  // Case matters for the word (LINK), not for the instruction (Comment, COMMENT).
  final t = text.replaceAllMapped(_re(r'\b(comment|type|drop|the word|below)\b'), (m) => m[0]!.toLowerCase());
  return _comment.firstMatch(t)?[1]?.trim();
}

/// Warning signs in plain words. An empty list never means "safe".
List<String> warnings(String text) => [
      if (_fee.hasMatch(text.replaceAll(_noFee, ' '))) _re(r'fully[- ]funded').hasMatch(text) ? 'says fully funded but mentions a fee' : 'mentions a fee',
      if (commentWord(text) != null) 'link only after commenting',
      if (_shortLink.hasMatch(text)) 'short link hides the real site',
    ];

// ---------- Deadlines and links ----------
const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const _days = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
const _mon = r'(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)';
final _dayMonth = _re(r'\b(\d{1,2})(?:st|nd|rd|th)?[\s\-]+(?:of\s+)?' + _mon + r'\b\.?(?:,?\s*(20\d\d))?');
final _monthDay = _re(r'\b' + _mon + r'\b\.?\s+(\d{1,2})(?!\d)(?:st|nd|rd|th)?(?:,?\s*(20\d\d))?');
final _isoDate = RegExp(r'\b(20\d\d)-(\d\d)-(\d\d)\b');
final _numDate = RegExp(r'(?<![\d/.-])(\d{1,2})[/.-](\d{1,2})[/.-](20\d\d|\d\d)(?![\d/-])');
final _relative = _re(r'\b(today|tonight|tomorrow|(?<!next\s)(?:this\s+)?(sunday|monday|tuesday|wednesday|thursday|friday|saturday))\b');
final _dueWords = _re(r'\bdeadl|\b(?:apply by|apply before|closes?|closing|due|before|ends?|until|last date)\b');
final linkRe = _re(r'(?<![@\w.])(?:https?://)?(?:[a-z0-9\-]+\.)+(?:com|org|net|io|edu|ke|dev|ai|app|ly|gle|co|zm|me|tech|global)\b(?:/[^\s,)]*)?');

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Best deadline in the text. A date with no year, or "closes Friday", counts only next to a deadline word,
/// and is worked out from the day the screenshot was taken, not from today.
DateTime? findDeadline(String t, DateTime shotAt, {DateTime? now}) {
  final seen = _dateOnly(shotAt);
  final today = _dateOnly(now ?? DateTime.now());
  final found = <({DateTime d, bool due})>[];
  bool nearDue(int at) => _dueWords.hasMatch(t.substring(max(0, at - 40), at));
  void add(int at, int? y, int m, int day) {
    final due = nearDue(at);
    if (y == null && !due) return;
    var d = DateTime(y ?? seen.year, m, day);
    if (d.month != m) return; // 31 Feb and the like
    if (y == null && d.isBefore(DateTime(seen.year, seen.month, seen.day - 30))) d = DateTime(d.year + 1, m, day);
    found.add((d: d, due: due));
  }

  int mon(String s) => _months.indexOf(s.substring(0, 3).toLowerCase()) + 1;
  for (final x in _dayMonth.allMatches(t)) {
    add(x.start, int.tryParse(x[3] ?? ''), mon(x[2]!), int.parse(x[1]!));
  }
  for (final x in _monthDay.allMatches(t)) {
    add(x.start, int.tryParse(x[3] ?? ''), mon(x[1]!), int.parse(x[2]!));
  }
  for (final x in _isoDate.allMatches(t)) {
    add(x.start, int.parse(x[1]!), int.parse(x[2]!), int.parse(x[3]!));
  }
  for (final x in _numDate.allMatches(t)) {
    // Kenya writes the day first. Swap only when that cannot be a date.
    var day = int.parse(x[1]!), m = int.parse(x[2]!);
    if (m > 12 && day <= 12) (day, m) = (m, day);
    final y = int.parse(x[3]!);
    if (m >= 1 && m <= 12) add(x.start, y < 100 ? 2000 + y : y, m, day);
  }
  for (final x in _relative.allMatches(t)) {
    if (!nearDue(x.start)) continue;
    final ahead = x[2] != null ? (_days.indexOf(x[2]!.toLowerCase()) + 1 - seen.weekday + 7) % 7 : (x[1]!.toLowerCase() == 'tomorrow' ? 1 : 0);
    found.add((d: DateTime(seen.year, seen.month, seen.day + ahead), due: true));
  }
  if (found.isEmpty) return null;
  final due = found.where((f) => f.due).toList();
  final pool = due.isNotEmpty ? due : found;
  pool.sort((a, b) => a.d.compareTo(b.d));
  return pool.firstWhere((f) => !f.d.isBefore(today), orElse: () => pool.last).d;
}
