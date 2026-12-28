// The real phone client talking to the real laptop program.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:screenshot_triage/laptop.dart';

void main() {
  late Process p;
  late Directory out;
  var address = '', code = '';
  setUp(() async {
    out = await Directory.systemTemp.createTemp('st');
    p = await Process.start('node', ['../desktop/server.mjs', '--port', '0', '--out', out.path]);
    final said = StringBuffer();
    await for (final part in p.stdout.transform(utf8.decoder)) {
      said.write(part);
      if ('$said'.contains('Ctrl+C')) break;
    }
    address = '127.0.0.1:${RegExp(r':(\d+)').firstMatch('$said'.split('Address:')[1])![1]}';
    code = RegExp(r'Code:\s+([\w-]+)').firstMatch('$said')![1]!;
  });
  tearDown(() async {
    p.kill();
    await p.exitCode;
    await out.delete(recursive: true);
  });
  final picture = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, ...utf8.encode('a picture, not a real one')]);
  final sha = sha1.convert(picture).toString();

  test('connect, copy, check, and notice a damaged copy', () async {
    await expectLater(Laptop.pair(address, 'wrongcode1'), throwsA(isA<LaptopError>().having((e) => e.status, 'status', 403)));
    final l = await Laptop.pair(address, ' ${code.toUpperCase()} ');
    expect(await l.have([sha]), isEmpty);
    expect(await l.send(picture, sha: sha, bucket: 'keep', created: 1766900000), isTrue);
    expect(await l.have([sha]), {sha});
    expect(await l.check([sha]), {sha});
    await l.list([{'title': 'Bursary', 'due': '2027-01-05', 'sha': sha, 'bucket': 'keep'}], []);
    expect(File('${out.path}/Opportunities.csv').readAsStringSync(), contains('Bursary'));
    expect(await l.links(), isEmpty);
    out.listSync(recursive: true).whereType<File>().singleWhere((f) => f.path.endsWith('.png')).writeAsStringSync('damaged');
    expect(await l.check([sha]), isEmpty);
  });
  test('another computer at the same address is refused', () async {
    final l = await Laptop.pair(address, code);
    await expectLater(Laptop(address, 'f' * 64, l.token).have([sha]), throwsA(isA<LaptopError>().having((e) => e.message, 'message', contains('not the laptop'))));
  });
}
