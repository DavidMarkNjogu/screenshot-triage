// Talks to desktop/server.mjs on your own Wi-Fi. The laptop's certificate is remembered when you
// connect, so no other computer can pretend to be it.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

class LaptopError implements Exception {
  final String message;
  final int status;
  LaptopError(this.message, [this.status = 0]);
  @override
  String toString() => message;
}

class Laptop {
  final String address, fingerprint, token;
  Laptop(this.address, this.fingerprint, this.token);

  static String proof(String code, String who, String fingerprint) => Hmac(sha256, utf8.encode(code)).convert(utf8.encode('$who|$fingerprint')).toString();
  static String _print(X509Certificate c) => sha256.convert(c.der).toString();

  static HttpClient _client(bool Function(X509Certificate) trust) => HttpClient(context: SecurityContext(withTrustedRoots: false))
    ..connectionTimeout = const Duration(seconds: 6)
    ..badCertificateCallback = (c, _, __) => trust(c);

  /// Connects for the first time with the code shown on the laptop.
  static Future<Laptop> pair(String address, String code) async {
    code = code.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    var seen = '';
    // Read the certificate first and send nothing. The next connection accepts only that one.
    final look = _client((c) {
      seen = _print(c);
      return true;
    });
    try {
      await _call(look, address, '', 'GET', '/links');
    } on LaptopError catch (e) {
      if (e.status != 401) rethrow;
    } finally {
      look.close(force: true);
    }
    final r = await Laptop(address, seen, '')._send('POST', '/pair', utf8.encode(jsonEncode({'proof': proof(code, 'phone', seen), 'name': 'phone'})));
    if (r['proof'] != proof(code, 'laptop', seen)) throw LaptopError('That is not your laptop. Nothing was sent.');
    return Laptop(address, seen, r['token'] as String);
  }

  static Future<Map<String, dynamic>> _call(HttpClient c, String address, String token, String method, String path, [List<int>? body]) async {
    try {
      final q = await c.openUrl(method, Uri.parse('https://$address$path'));
      q.headers.set('authorization', 'Bearer $token');
      if (body != null) {
        q.contentLength = body.length;
        q.add(body);
      }
      final res = await q.close().timeout(const Duration(minutes: 3));
      final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
      if (res.statusCode != 200) throw LaptopError('${j['error'] ?? 'The laptop said no.'}', res.statusCode);
      return j;
    } on LaptopError {
      rethrow;
    } on HandshakeException {
      throw LaptopError('This is not the laptop you connected before. Connect again if you moved the folder.');
    } catch (_) {
      throw LaptopError('Could not reach the laptop. Check that its window is open and both are on the same Wi-Fi.');
    }
  }

  Future<Map<String, dynamic>> _send(String method, String path, [List<int>? body]) async {
    final c = _client((x) => _print(x) == fingerprint);
    try {
      return await _call(c, address, token, method, path, body);
    } finally {
      c.close(force: true);
    }
  }

  Future<Set<String>> _shas(String path, Iterable<String> shas, String key) async =>
      ((await _send('POST', path, utf8.encode(jsonEncode({'shas': shas.toList()}))))[key] as List).cast<String>().toSet();

  /// Already there, as far as the laptop remembers.
  Future<Set<String>> have(Iterable<String> shas) => _shas('/have', shas, 'have');

  /// Read back from the laptop's disk just now. Only these may be cleared from the phone.
  Future<Set<String>> check(Iterable<String> shas) => _shas('/check', shas, 'ok');

  Future<bool> send(Uint8List bytes, {required String sha, required String bucket, required int created}) async =>
      (await _send('POST', '/shot?sha=$sha&bucket=$bucket&created=$created', bytes))['copied'] == true;

  /// Returns something to tell the owner, or an empty text.
  Future<String> list(List<Map<String, Object?>> items, List<String> binned) async =>
      '${(await _send('POST', '/list', utf8.encode(jsonEncode({'items': items, 'binned': binned}))))['note'] ?? ''}';

  Future<List<Map<String, dynamic>>> links() async => ((await _send('GET', '/links'))['links'] as List).cast<Map<String, dynamic>>();
}
