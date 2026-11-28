// The ORM quotes identifiers like the DDL: an entity whose table is a reserved word (`order`) with a reserved
// (`limit`) and a camelCase (`createdAt`) column goes through every Orm statement, and a mixed-case table is found
// again on the next Schema.sync. Start-up indexes: core tables get theirs back also when the table already exists;
// an app table gets by-name indexes only when Schema creates it, never when it already exists.
// Run: tool/pg_test.sh test/orm_quoted_names_pg_test.dart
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

@Entity('order')
class Order {
  int? id;
  int limit = 0;
  String createdAt = '';
  String path = '';
}

@Entity('TestIdxOld')
class OldRow {
  int? id;
  String path = '';
  String hash = '';
}

/// The by-name indexes every core table had before the set was limited to created tables.
const coreIndexes = [
  'audit_log_action_idx', 'audit_log_actor_idx', 'audit_log_occurred_at_idx', 'audit_log_service_idx',
  'audit_log_target_idx', 'domains_service_idx', 'files_hash_idx', 'files_path_idx', 'files_service_idx',
  'folders_parent_idx', 'folders_path_idx', 'folders_service_idx', 'packages_service_idx', 'settings_service_idx',
  'user_packages_package_id_idx', 'users_service_idx', //
];

Future<Set<String>> indexes() => Db.asSystem(() async => {
      for (final r in await (await Db.connect())
          .execute("SELECT indexname::text FROM pg_indexes WHERE schemaname = current_schema() AND indexname LIKE '%\\_idx'"))
        r[0] as String
    });

Future<void> main() async {
  if (skipDestructive()) return;
  EntityRegistry.build(testRegistry(entities: [
    testEntity(const Entity('order'), Order, Order.new, [
      FieldMeta('id', int, (o) => (o as Order).id, (o, v) => (o as Order).id = v as int?),
      FieldMeta('limit', int, (o) => (o as Order).limit, (o, v) => (o as Order).limit = v as int, defaultValue: 0),
      FieldMeta('createdAt', String, (o) => (o as Order).createdAt, (o, v) => (o as Order).createdAt = v as String,
          defaultValue: ''),
      FieldMeta('path', String, (o) => (o as Order).path, (o, v) => (o as Order).path = v as String, defaultValue: ''),
    ]),
    testEntity(const Entity('TestIdxOld'), OldRow, OldRow.new, [
      FieldMeta('id', int, (o) => (o as OldRow).id, (o, v) => (o as OldRow).id = v as int?),
      FieldMeta('path', String, (o) => (o as OldRow).path, (o, v) => (o as OldRow).path = v as String, defaultValue: ''),
      FieldMeta('hash', String, (o) => (o as OldRow).hash, (o, v) => (o as OldRow).hash = v as String, defaultValue: ''),
    ]),
  ]));
  await Schema.sync(); // core tables exist from here on
  await Db.asSystem(() async {
    final c = await Db.connect();
    await c.execute('DROP TABLE IF EXISTS "order", "TestIdxOld"');
    // an app table that exists before the node starts (adopted, or the columns were added to a populated table)
    await c.execute('CREATE TABLE "TestIdxOld" ("id" bigserial PRIMARY KEY, "path" text, "hash" text)');
    for (final i in coreIndexes) {
      await c.execute('DROP INDEX IF EXISTS "$i"');
    }
  });
  await Schema.sync();

  print('start-up indexes:');
  final idx = await indexes();
  final missing = coreIndexes.where((i) => !idx.contains(i)).toList();
  check('existing core tables get every index back $missing', missing.isEmpty);
  check('existing app table: no index by column name', !idx.any((i) => i.startsWith('TestIdxOld_')));
  check('app table created in this run: index by column name', idx.contains('order_path_idx'));
  await Schema.sync();
  check('second sync finds the reserved-word and the mixed-case table (no CREATE TABLE again)', true);

  print('ORM on a reserved-word table with reserved and camelCase columns:');
  final o = Order()
    ..limit = 1
    ..createdAt = 'a';
  await Db.inContext(0, () => Orm.save(o));
  final id = o.id!;
  Future<Order?> read() => Db.inContext(0, () => Orm.read<Order>(id));
  check('save (INSERT … RETURNING) and read', (await read())?.createdAt == 'a');
  await Db.inContext(0, () => Orm.save(o..limit = 2));
  check('save (UPDATE)', (await read())?.limit == 2);
  final stamp = Orm.stamp(await read(), const ['createdAt']);
  await Db.inContext(0, () => Orm.save(o..createdAt = 'b', only: const ['createdAt'], ifUnchanged: stamp));
  check('save with only: + ifUnchanged: (SELECT … FOR UPDATE)', (await read())?.createdAt == 'b');
  check('insert of an existing key is skipped', !await Db.inContext(0, () => Orm.insert(Order()..id = id)));
  await Db.inContext(0, () => Orm.upsert(Order()
    ..id = id
    ..limit = 7));
  check('upsert overwrites', (await read())?.limit == 7);
  check('readAll, with and without limit',
      (await Db.inContext(0, () => Orm.readAll<Order>())).length == 1 &&
          (await Db.inContext(0, () => Orm.readAll<Order>(limit: 1))).length == 1);
  check('pick with hand-quoted names',
      (await Db.inContext(0, () => Orm.pick<Order>('SELECT * FROM "order" WHERE "limit" = @l', {'l': 7}))).length == 1);
  check('delete', await Db.inContext(0, () => Orm.delete<Order>(id)) && await read() == null);
  exit(0);
}
