// Signing needs a usable IGNIS_KEY: without one it throws instead of signing with the empty-string key, and the hex
// letter case of the variable does not change the signature. The key is read once per process — a child per case.
import 'dart:io';

import 'package:ignis/engine/signature.dart';

void check(String description, bool condition) {
  if (!condition) throw AssertionError('NOT PASSED: $description');
  print('  ok — $description');
}

Future<void> main(List<String> a) async {
  if (a.isNotEmpty) {
    try {
      stdout.write(Signing.textValue('t', 'x'));
    } on StateError {
      stdout.write('StateError');
    }
    return;
  }
  Future<String> signature(String key) async => (await Process.run(
          Platform.resolvedExecutable, [Platform.script.toFilePath(), 'child'],
          environment: {'IGNIS_KEY': key}))
      .stdout as String;
  const key = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  // vector computed with the code from before the change: signatures of a lower-case key must not move
  check('lower-case key — signature unchanged (known vector)', await signature(key) == '9fc393b22248348ba122050a786760ca');
  check('upper-case spelling of the same key — the same signature',
      await signature(key.toUpperCase()) == '9fc393b22248348ba122050a786760ca');
  check('another key — another signature',
      RegExp(r'^[0-9a-f]{32}$').hasMatch(await signature('fedcba9876543210' * 4)) &&
          await signature('fedcba9876543210' * 4) != '9fc393b22248348ba122050a786760ca');
  check('no key — StateError, not a signature with the empty key', await signature('') == 'StateError');
  check('malformed or trivial key — StateError', await signature('abc') == 'StateError' && await signature('0' * 64) == 'StateError');
}
