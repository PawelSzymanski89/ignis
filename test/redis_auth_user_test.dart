// IGNIS-055: IGNIS_REDIS_USER → `AUTH user pass` (a Redis 6+ ACL user); unset keeps the bytes of `AUTH pass`.
// IGNIS_REDIS_PORT goes through Engine.parseEnvInt — a typo names the variable.
// No database, no real Redis: the parent runs a tiny RESP server that records what arrives and re-runs this file
// as a child pointed at it (IGNIS_REDIS_* are read from the process environment).
import 'dart:convert';
import 'dart:io';

import 'package:ignis/engine/redis.dart';

void check(String description, bool condition) {
  if (!condition) throw AssertionError('NOT PASSED: $description');
  print('  ok — $description');
}

Future<void> main() async {
  if (Platform.environment['IGNIS_TEST_CHILD'] == '1') {
    try {
      print(await Redis.cmd(['PING']));
    } catch (e) {
      print(e);
    }
    exit(0);
  }
  var received = '';
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((c) {
    c.done.catchError((_) {});
    c.cast<List<int>>().transform(utf8.decoder).listen((chunk) {
      received += chunk;
      // one reply per command: every command here is an array, so `*` at a line start counts them
      for (final _ in RegExp(r'^\*', multiLine: true).allMatches(chunk)) {
        c.write('+OK\r\n');
      }
    }, onError: (_) {}, onDone: c.destroy);
  });

  /// Child with [env] on top of the Redis address; returns (what the server received, the child's output).
  Future<(String, String)> run(Map<String, String> env) async {
    received = '';
    final r = await Process.run(Platform.resolvedExecutable, ['run', Platform.script.toFilePath()],
        includeParentEnvironment: false,
        environment: {
          'IGNIS_TEST_CHILD': '1', 'IGNIS_REDIS_HOST': '127.0.0.1', 'IGNIS_REDIS_PORT': '${server.port}',
          'PATH': Platform.environment['PATH'] ?? '', 'HOME': Platform.environment['HOME'] ?? '', ...env});
    return (received, '${r.stdout}${r.stderr}');
  }

  const ping = '*1\r\n\$4\r\nPING\r\n';
  var (wire, out) = await run({'IGNIS_REDIS_PASS': 'p'});
  check('password only → the bytes of `AUTH p`, as before (${jsonEncode(wire)})',
      wire == '*2\r\n\$4\r\nAUTH\r\n\$1\r\np\r\n$ping');
  (wire, out) = await run({'IGNIS_REDIS_PASS': 'p', 'IGNIS_REDIS_USER': 'u'});
  check('user and password → `AUTH u p` (${jsonEncode(wire)})',
      wire == '*3\r\n\$4\r\nAUTH\r\n\$1\r\nu\r\n\$1\r\np\r\n$ping');
  (wire, out) = await run({'IGNIS_REDIS_USER': 'u'});
  check('user without a password → no AUTH, as before (${jsonEncode(wire)})', wire == ping);
  (wire, out) = await run({'IGNIS_REDIS_PORT': '63x9'});
  check('IGNIS_REDIS_PORT=63x9 → the error names the variable (${out.trim()})', out.contains('IGNIS_REDIS_PORT=63x9'));

  await server.close();
  print('\nALL PASSED');
  exit(0);
}
