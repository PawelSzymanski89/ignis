// IGNIS-055: the settings cache (settings:N) has the generation guard of the permission cache — a read that started
// before a save must not put the old settings back after the drop (for the 60 s TTL), a transaction that saved a
// setting reads its own row and never puts it in Redis, and a retried drop bumps the generation too.
// Redis refuses DEL through an ACL on the default user (the throw-away redis-server of tool/pg_test.sh).
// Run: tool/pg_test.sh test/settings_stale_cache_pg_test.dart
import 'dart:async';
import 'dart:io';

import 'package:ignis/ignis.dart';
// ignore: unused_import
import 'package:ignis/entities.dart';
import 'package:ignis/ignis_registry.g.dart';
import 'pg_guard.dart';

void check(String description, bool condition) {
  if (!condition) throw AssertionError('NOT PASSED: $description');
  print('  ok — $description');
}

Future<void> main() async {
  if (skipDestructive()) return;
  EntityRegistry.build(ignisRegistry);
  await Schema.sync();
  const service = 55, key = 'test.stale_probe', entry = 'settings:$service', genKey = '{settings:$service}:gen';
  Future<String?> read() async => (await Db.asSystem(() => Permissions.settings(service)))[key];

  await Db.asSystem(() => Permissions.saveSetting(service, key, 'a'));

  final reached = Completer<void>(), resume = Completer<void>();
  Permissions.debugBeforeCacheWrite = () {
    reached.complete();
    return resume.future;
  };
  final early = read(); // DB read done, paused before the cache write
  await reached.future;
  Permissions.debugBeforeCacheWrite = null;
  await Db.asSystem(() => Permissions.saveSetting(service, key, 'b')); // the save commits meanwhile
  resume.complete();
  check('the paused read saw the value from before the save', await early == 'a');
  check('a read from before the save does not write its stale value', await Redis.get(entry) == null);
  check('the next read returns b', await read() == 'b');
  check('and caches normally', await Redis.get(entry) != null);

  await Redis.del(entry);
  String? inside;
  var cachedInside = true;
  try {
    await Db.asSystem(() async {
      await Permissions.saveSetting(service, key, 'c');
      inside = (await Permissions.settings(service))[key];
      cachedInside = await Redis.get(entry) != null;
      throw StateError('rollback');
    });
  } on StateError catch (_) {}
  check('a transaction reads the setting it has just saved', inside == 'c');
  check('its uncommitted value is not put in the cache', !cachedInside);
  check('after ROLLBACK the cache is still empty', await Redis.get(entry) == null);
  check('and the committed value is back', await read() == 'b');

  // a read on a cache hit inside the transaction must see its own save as well
  check('settings:$service is cached again', await Redis.get(entry) != null);
  await Db.asSystem(() async {
    await Permissions.saveSetting(service, key, 'd');
    inside = (await Permissions.settings(service))[key];
  });
  check('a cached entry does not hide the transaction\'s own save', inside == 'd');

  await Redis.cmd(['ACL', 'SETUSER', 'default', '-del']);
  String? genFailed;
  try {
    await Db.asSystem(() => Permissions.saveSetting(service, key, 'e'));
    genFailed = await Redis.get(genKey);
  } finally {
    await Redis.cmd(['ACL', 'SETUSER', 'default', '+del']);
  }
  final until = DateTime.now().add(const Duration(seconds: 15));
  while (DateTime.now().isBefore(until) && await Redis.get(genKey) == genFailed) {
    await Future.delayed(const Duration(milliseconds: 200));
  }
  check('the retried drop bumps the generation (a read in flight cannot write after it)',
      int.parse(await Redis.get(genKey) ?? '0') > int.parse(genFailed ?? '0'));
  check('settings() returns e', await read() == 'e');

  print('\nALL PASSED');
  exit(0);
}
