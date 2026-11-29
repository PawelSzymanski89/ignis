// IGNIS-056.2: a connection whose AUTH fails (-WRONGPASS) or times out is closed by the client. Before, each next
// command opened a new socket and the old one stayed open — a node with a wrong password filled maxclients of the
// shared Redis.
// No database, no real Redis: the parent runs a tiny RESP server and re-runs this file as a child pointed at it
// (IGNIS_REDIS_* are read from the process environment).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ignis/engine/redis.dart';

void check(String description, bool condition) {
  if (!condition) throw AssertionError('NOT PASSED: $description');
  print('  ok — $description');
}

Future<void> main() async {
  if (Platform.environment['IGNIS_TEST_CHILD'] != null) {
    await _child(Platform.environment['IGNIS_TEST_CHILD']!);
    return;
  }

  // wrong password: 20 commands → the client closes every rejected socket
  final wrong = await _FakeRedis.start(silentAuth: false);
  final child = await _spawn('wrongpass', wrong.port);
  await child.done;
  await Future<void>.delayed(const Duration(seconds: 1));
  check('20 × -WRONGPASS: ${wrong.accepted} sockets, ${wrong.open} left open by the client (≤ 1)',
      wrong.accepted >= 20 && wrong.open <= 1);
  child.kill();
  await wrong.close();

  // AUTH never answered: after the 2 s limit (+ slack) the client closes the socket
  final silent = await _FakeRedis.start(silentAuth: true);
  final child2 = await _spawn('silent', silent.port);
  await silent.firstAccept.future;
  await Future<void>.delayed(const Duration(milliseconds: 2500));
  check('AUTH without a reply: ${silent.accepted} socket(s), ${silent.open} still open after 2.5 s',
      silent.accepted == 1 && silent.open == 0);
  child2.kill();
  await silent.close();
  print('\nALL PASSED');
}

class _Child {
  _Child(this.p, this.done);
  final Process p;
  final Future<void> done;
  void kill() => p.kill();
}

/// The child keeps running after its commands, so sockets it did not close stay open until it is killed.
Future<_Child> _spawn(String mode, int port) async {
  final p = await Process.start(Platform.resolvedExecutable, ['run', Platform.script.toFilePath()], environment: {
    'IGNIS_TEST_CHILD': mode,
    'IGNIS_REDIS_HOST': '127.0.0.1',
    'IGNIS_REDIS_PORT': '$port',
    'IGNIS_REDIS_PASS': 'bad',
  });
  p.stderr.listen(stderr.add);
  final done = Completer<void>();
  p.stdout.transform(utf8.decoder).listen((s) {
    stdout.write(s);
    if (s.contains('child done') && !done.isCompleted) done.complete();
  });
  return _Child(p, done.future);
}

Future<void> _child(String mode) async {
  stdin.listen((_) {}, onDone: () => exit(0)); // the parent is gone
  final n = mode == 'wrongpass' ? 20 : 1;
  for (var i = 0; i < n; i++) {
    try {
      await Redis.get('k');
    } catch (_) {}
  }
  print('child done');
  await Future<void>.delayed(const Duration(seconds: 30));
}

class _FakeRedis {
  _FakeRedis(this._s);
  final ServerSocket _s;
  var accepted = 0;
  var open = 0;
  final firstAccept = Completer<void>();
  int get port => _s.port;

  /// AUTH → -WRONGPASS, or no reply with [silentAuth]. [open] counts sockets the client has not closed.
  static Future<_FakeRedis> start({required bool silentAuth}) async {
    final f = _FakeRedis(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
    f._s.listen((c) {
      f.accepted++;
      f.open++;
      if (!f.firstAccept.isCompleted) f.firstAccept.complete();
      var closed = false;
      void gone() {
        if (closed) return;
        closed = true;
        f.open--;
        c.destroy();
      }

      c.done.catchError((_) {});
      c.listen((data) {
        if (!silentAuth && utf8.decode(data, allowMalformed: true).toUpperCase().contains('AUTH')) {
          c.write('-WRONGPASS invalid username-password pair\r\n');
        }
      }, onError: (_) => gone(), onDone: gone);
    });
    return f;
  }

  Future<void> close() => _s.close();
}
