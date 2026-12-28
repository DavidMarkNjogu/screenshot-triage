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

final _email = RegExp(r'[\w.+-]+@[\w-]+\.\w+');

/// The links, numbers and dates in a text, without clock times and battery levels. Two pictures
/// that look alike but differ here are not the same: a ticket code or an amount has changed.
String facts(String text) {
  final t = text.toLowerCase().replaceAll(RegExp(r'\b\d{1,2}:\d{2}\b|\b\d{1,3}\s?%'), ' ');
  return ({for (final m in linkRe.allMatches(t)) m[0]!, for (final m in RegExp(r'[a-z0-9]*\d[a-z0-9]*').allMatches(t)) m[0]!}.toList()..sort()).join(' ');
}

bool isProtected(Map<String, Object?> r) {
  final t = (r['text'] as String?) ?? '';
  return ((r['reason'] as String?) ?? '').contains('error') || _email.hasMatch(t) || linkRe.hasMatch(t) || _protect.any((re) => re.hasMatch(t));
}

// ---------- Private text: read, recognised, then forgotten ----------
// Matched on one long line, because text read from a picture breaks anywhere.
const _ksh = r'(?:ksh|kes|kshs)\.?\s?\d';
const _num = r'(?!20\d\d\b)(?:\d{4,8}|\d{3}[ -]\d{3})\b';
final _payment = _re([
  r'\b(?=[A-Z0-9]*\d)[A-Z][A-Z0-9]{9}\s+(?:confirmed|imethibitishwa)\b',
  r'\b(?:confirmed|imethibitishwa)\b.{0,10}' + _ksh,
  r'\b(?:m-?pesa|account|available|avail|acc?t?)\.?\s+bal(?:ance)?\b.{0,15}' + _ksh,
  r'\b(?:salio|umepokea|umetuma|umelipa)\b.{0,25}' + _ksh,
  r"\byou(?:'ve| have)\s+(?:sent|received|paid)\s+" + _ksh,
  r'\b(?:credited|debited)\b.{0,20}' + _ksh,
  r'\bm-?pesa\s+(?:sent to|paid to|received from)\b',
  r'\b(?:transaction cost|fuliza)\b.{0,30}' + _ksh,
].join('|'));
final _oneTime = _re([
  r'(?<!\b(?:zip|postal|promo|discount|coupon|voucher|area|country|course|unit|referral|invite|ussd)\s)\b(?:otp|pin|passcode|code)\b(?:\s+is)?\s*[:-]?\s*' + _num,
  r'\b(?:one[- ]time|verification|security|login|confirmation|recovery)\s+(?:code|password|pin)s?\b.{0,40}\b' + _num,
  r'\b' + _num + r'\s+is\s+your\b.{0,40}\b(?:code|otp|pin)\b',
  r'\b(?:use|enter)\s+(?:code\s+)?' + _num + r'\s+to\s+(?:verify|log ?in|sign ?in|confirm|reset|complete)\b',
].join('|'));
final _identity = _re([
  r'\b(?:national id|id no|id number|id card|identity card|passport no|passport number|kra pin|personal identification number)\b.{0,50}?(?<!\d[ -]?)(?<!\b(?:paybill|till|account)\D{0,12})\b[A-Z]{0,2}\d{6,9}[A-Z]?\b',
  r'\b(?!(?:20\d\d[ -]){2})(?:\d{4}[ -]){3}\d{4}\b',
  r'\b[456]\d{15}\b',
].join('|'));
final _password = _re(r'\bpassword\s*(?:is\s*)?(?:[:=]\s*\S{4,}|(?=\S*\d)\S{5,})');
final _meeting = _re(r'\bzoom\b|\bwebinar\b|\bmeeting id\b|\bgoogle meet\b');
final _strong = _re(r'scholarship|bursary|fellowship|internship|hackathon|stipend|fully funded|vacanc|hiring|call for|deadline|applications?\b|\bapply\s+(?:now|by|before|here|at|for|via)\b|\bregister\b|registration');
final _chat = _re(r'\blast seen (?:today|yesterday|at|on|recently|\d)|\btype a message\b|\bmessages and calls are end-to-end encrypted\b');
// Instagram profiles have a Message button too, so it needs a second sign.
final _messageBox = RegExp(r'^\s*message\s*$', caseSensitive: false, multiLine: true);
final _online = RegExp(r'\bonline\s*$', caseSensitive: false, multiLine: true);

/// Why this text must stay out of the ledger, or null. A chat about an opportunity is allowed.
String? privateReason(String text) {
  final t = text.replaceAll(RegExp(r'\s+'), ' ');
  if (_payment.hasMatch(t)) return 'payment message';
  if (!_meeting.hasMatch(t) && _oneTime.hasMatch(t)) return 'one-time code';
  if (_identity.hasMatch(t)) return 'ID or card number';
  // A password printed on a poster is not a secret.
  final shared = _meeting.hasMatch(t) || (_strong.hasMatch(t) && !_re(r'\byour\b.{0,20}\bpassword\b').hasMatch(t));
  if (!shared && _password.hasMatch(t)) return 'password';
  final times = RegExp(r'\b\d{1,2}:\d{2}\b').allMatches(text).length;
  final chat = _chat.hasMatch(t) || (_messageBox.hasMatch(text) && (_online.hasMatch(text) || times >= 3));
  return chat && !_strong.hasMatch(t) ? 'chat' : null;
}

// ---------- Warning signs ----------
final _noFee = _re(r'\b(?:no|without|zero|free of)\s+(?:\w+\s+){0,4}fees?\b|\bfees?\s+(?:is|are)?\s*(?:waived|covered|not required)\b');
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
final _dayMonth = _re(r'\b(\d{1,2})(?:st|nd|rd|th)?[\s\-]*(?:of\s+)?' + _mon + r'\b\.?(?:,?\s*(20\d\d))?');
final _monthDay = _re(r'\b' + _mon + r'\b\.?\s+(\d{1,2})(?!\d)(?:st|nd|rd|th)?(?:,?\s*(20\d\d))?');
final _isoDate = RegExp(r'\b(20\d\d)-(\d\d)-(\d\d)\b');
final _numDate = RegExp(r'(?<![\d/.-])(\d{1,2})[/.-](\d{1,2})[/.-](20\d\d|\d\d)(?![\d/-])');
final _relative = _re(r'\b(today|tonight|tomorrow|(?<!next\s)(?:this\s+)?(sunday|monday|tuesday|wednesday|thursday|friday|saturday))\b');
final _dueWords = _re(r'\bdeadl|\b(?:apply by|apply before|closes?|closing|due|before|ends?|until|last date|last day)\b');
final _by = _re(r'\bby\s+(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day,?\s+)?(?:the\s+)?$');
final _extended = _re(r'\bextend\w*\b[^.!\n]{0,30}$');
final _daySlash = RegExp(r'(?<![\d/.-])(\d{1,2})/(\d{1,2})(?![\d/.-]|\s?%)'); // 15/01, only next to a deadline word
final linkRe = _re(r'(?<![@\w.])(?:https?://)?(?:[a-z0-9\-]+\.)+(?:com|org|net|io|edu|ke|dev|ai|app|ly|gle|co|zm|me|tech|global)\b(?:/[^\s,)]*)?');

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

typedef _Found = ({DateTime d, bool due, bool extended, bool word});

/// Every date in the text, earliest first, and whether a deadline word stands before it.
List<_Found> _datesIn(String t, DateTime shotAt) {
  final seen = _dateOnly(shotAt);
  final dates = <({int at, int end, int? y, int m, int day, String? word})>[];
  void put(Match x, int? y, int m, int day) => dates.add((at: x.start, end: x.end, y: y, m: m, day: day, word: null));
  // Kenya writes the day first. Swap only when that cannot be a date.
  void putDayFirst(Match x, int? y, int a, int b) => b > 12 && a <= 12 ? put(x, y, a, b) : put(x, y, b, a);
  int mon(String s) => _months.indexOf(s.substring(0, 3).toLowerCase()) + 1;

  for (final x in _dayMonth.allMatches(t)) {
    put(x, int.tryParse(x[3] ?? ''), mon(x[2]!), int.parse(x[1]!));
  }
  for (final x in _monthDay.allMatches(t)) {
    put(x, int.tryParse(x[3] ?? ''), mon(x[1]!), int.parse(x[2]!));
  }
  for (final x in _isoDate.allMatches(t)) {
    put(x, int.parse(x[1]!), int.parse(x[2]!), int.parse(x[3]!));
  }
  for (final x in _numDate.allMatches(t)) {
    final y = int.parse(x[3]!);
    putDayFirst(x, y < 100 ? 2000 + y : y, int.parse(x[1]!), int.parse(x[2]!));
  }
  for (final x in _daySlash.allMatches(t)) {
    if (x[0] != '24/7') putDayFirst(x, null, int.parse(x[1]!), int.parse(x[2]!));
  }
  // "Friday, 15 January" is one date. A weekday on its own is worked out from the day of the screenshot.
  final full = [...dates];
  for (final x in _relative.allMatches(t)) {
    if (full.any((f) => f.at >= x.end && f.at - x.end <= 3)) continue;
    dates.add((at: x.start, end: x.end, y: null, m: 0, day: 0, word: (x[2] ?? x[1]!).toLowerCase()));
  }
  dates.sort((a, b) => a.at.compareTo(b.at));

  final found = <_Found>[];
  var last = 0; // a deadline word belongs to the first date after it, not to the ones after that
  for (final x in dates) {
    final lead = t.substring(min(max(last, x.at - 40), x.at), x.at);
    last = max(last, x.end);
    final extended = _extended.hasMatch(lead);
    final due = extended || _dueWords.hasMatch(lead) || _by.hasMatch(lead);
    if (x.word != null) {
      if (!due) continue;
      final k = _days.indexOf(x.word!);
      final ahead = k >= 0 ? (k + 1 - seen.weekday + 7) % 7 : (x.word == 'tomorrow' ? 1 : 0);
      found.add((d: DateTime(seen.year, seen.month, seen.day + ahead), due: true, extended: false, word: true));
      continue;
    }
    if (x.y == null && !due) continue;
    var d = DateTime(x.y ?? seen.year, x.m, x.day);
    if (x.m < 1 || x.m > 12 || d.month != x.m || x.day < 1) continue; // 31 Feb and the like
    if (x.y == null && d.isBefore(DateTime(seen.year, seen.month, seen.day - 30))) d = DateTime(d.year + 1, x.m, x.day);
    found.add((d: d, due: due, extended: extended, word: false));
  }
  return found..sort((a, b) => a.d.compareTo(b.d));
}

/// The deadline, only when it has surely passed: a deadline word stands before it, and no later date is mentioned.
/// Used for offering pictures to the bin, so when in doubt the answer is null.
DateTime? passedDeadline(String t, DateTime shotAt, DateTime now) {
  final found = _datesIn(t, shotAt);
  if (found.isEmpty || !found.any((f) => f.due) || !found.last.d.isBefore(_dateOnly(now))) return null;
  return found.last.d;
}

/// Best deadline in the text. A date with no year, or "closes Friday", counts only next to a deadline word,
/// and is worked out from the day the screenshot was taken, not from today.
DateTime? findDeadline(String t, DateTime shotAt, {DateTime? now}) {
  final today = _dateOnly(now ?? DateTime.now());
  final found = _datesIn(t, shotAt);
  if (found.isEmpty) return null;
  final extended = found.where((f) => f.extended).toList();
  if (extended.isNotEmpty) return extended.last.d;
  final written = found.where((f) => f.due && !f.word).toList(); // a written date beats a weekday
  final due = written.isNotEmpty ? written : found.where((f) => f.due).toList();
  final pool = due.isNotEmpty ? due : found;
  return pool.firstWhere((f) => !f.d.isBefore(today), orElse: () => pool.last).d;
}
