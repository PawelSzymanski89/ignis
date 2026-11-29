// IGNIS-056.1: the per-entity lock of Orm.save is fail-open with Redis down too. Before, an exception from Redis in
// Orm.lock made the save of an existing row throw (500 on every node), and one from Orm.unlock — in `finally`, after
// a successful UPDATE — rolled the whole request back.
// The parent re-runs this file as a child (a) with IGNIS_REDIS_PORT on a closed port, (b) against a fake Redis that
// grants SET … NX and then answers EVAL (the unlock) with -ERR, or drops the connection.
// Run: tool/pg_test.sh test/orm_lock_redis_down_pg_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:ignis/engine/annotations.dart';
import 'package:ignis/engine/db.dart';
import 'package:ignis/engine/orm.dart';
import 'package:ignis/engine/schema.dart';
// ignore: unused_import
import 'package:ignis/entities.dart';
import 'pg_guard.dart';
import 'registry_helper.dart';

void check(String description, bool condition) {
  if (!condition) throw AssertionError('NOT PASSED: $description');
  print('  ok — $description');
}

@Entity('test_lock_down', pk: 'code')
class LockDownRow {
  String code = '';
  String name = '';
}

Future<void> main() async {
  if (skipDestructive()) return;
  if (Platform.environment['IGNIS_TEST_CHILD'] == '1') {
    try {
      await _child();
    } catch (e) {
      print(e);
      exit(1);
    }
    exit(0);
  }

  final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final closedPort = probe.port;
  await probe.close();
  final down = await _run(closedPort);
  check('(a) Redis down: child passed', down.exitCode == 0);
  check('(a) the lock failure is logged once a minute, not per save',
      'Ignis orm: entity lock'.allMatches('${down.stderr}').length == 1);

  final fake = await _fakeRedis();
  final broken = await _run(fake.port);
  await fake.close();
  check('(b) unlock fails after the lock was taken: child passed', broken.exitCode == 0);
  print('\nALL PASSED');
}

Future<ProcessResult> _run(int redisPort) async {
  final r = await Process.run(Platform.resolvedExecutable, ['run', Platform.script.toFilePath()], environment: {
    'IGNIS_TEST_CHILD': '1',
    'IGNIS_REDIS_HOST': '127.0.0.1',
    'IGNIS_REDIS_PORT': '$redisPort',
  });
  stdout.write(r.stdout);
  stderr.write(r.stderr);
  return r;
}

Future<void> _child() async {
  EntityRegistry.build(testRegistry(entities: [
    testEntity(const Entity('test_lock_down', pk: 'code'), LockDownRow, LockDownRow.new, [
      FieldMeta('code', String, (o) => (o as LockDownRow).code, (o, v) => (o as LockDownRow).code = v as String,
          defaultValue: ''),
      FieldMeta('name', String, (o) => (o as LockDownRow).name, (o, v) => (o as LockDownRow).name = v as String,
          defaultValue: ''),
    ])
  ]));
  await Schema.sync();
  Future<String?> name(String code) => Db.asSystem(() async =>
      (await (await Db.connect()).execute(r'SELECT name FROM test_lock_down WHERE code = $1', parameters: [code]))
          .firstOrNull?[0] as String?);
  await Db.asSystem(() async => (await Db.connect()).execute('DELETE FROM test_lock_down'));

  for (final code in ['r1', 'r2']) {
    await Db.inContext(0, () => Orm.insert(LockDownRow()..code = code..name = 'old'));
    Object? error;
    try {
      await Db.inContext(0, () => Orm.save(LockDownRow()..code = code..name = 'new', only: const ['name']));
    } catch (e) {
      error = e;
    }
    check('$code: save of an existing row does not throw ($error)', error == null);
    check('$code: the new value is committed', await name(code) == 'new');
  }
  await Db.asSystem(() async => (await Db.connect()).execute('DELETE FROM test_lock_down'));
}

/// SET … NX → +OK; the first EVAL → -ERR, the next ones drop the connection without a reply.
Future<ServerSocket> _fakeRedis() async {
  var evals = 0;
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((c) {
    c.done.catchError((_) {});
    var buf = '';
    c.cast<List<int>>().transform(utf8.decoder).listen((chunk) {
      buf += chunk;
      while (true) {
        final parsed = _parse(buf);
        if (parsed == null) break;
        buf = buf.substring(parsed.$2);
        switch (parsed.$1.first.toUpperCase()) {
          case 'SET':
            c.write('+OK\r\n');
          case 'EVAL':
            if (evals++ == 0) {
              c.write('-ERR unlock refused\r\n');
            } else {
              c.destroy();
              return;
            }
          default:
            c.write('-ERR nope\r\n');
        }
      }
    }, onError: (_) {}, onDone: c.destroy);
  });
  return s;
}

/// One RESP array of bulk strings at the start of [b], with its length, or null if incomplete.
(List<String>, int)? _parse(String b) {
  if (!b.startsWith('*')) return null;
  var i = b.indexOf('\r\n');
  if (i < 0) return null;
  final n = int.parse(b.substring(1, i));
  var pos = i + 2;
  final out = <String>[];
  for (var k = 0; k < n; k++) {
    i = b.indexOf('\r\n', pos);
    if (i < 0) return null;
    final len = int.parse(b.substring(pos + 1, i));
    final start = i + 2;
    if (b.length < start + len + 2) return null;
    out.add(b.substring(start, start + len));
    pos = start + len + 2;
  }
  return (out, pos);
}
