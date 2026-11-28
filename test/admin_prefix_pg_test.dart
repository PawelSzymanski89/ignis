// The front-to-panel redirect on a tenant's own domain takes only `/admin` and `/admin/...` — a front path
// that merely starts with those letters (`/administracja`, `/admin-foo`) is the application's, not the panel's.
// Run: tool/pg_test.sh test/admin_prefix_pg_test.dart
import 'dart:io';

import 'package:ignis/ignis.dart';
// ignore: unused_import
import 'package:ignis/entities.dart';
import 'package:postgres/postgres.dart' show Sql;
import 'pg_guard.dart';
import 'registry_helper.dart';

void check(String description, bool condition) {
  if (!condition) throw AssertionError('NOT PASSED: $description');
  print('  ok — $description');
}

Future<void> main() async {
  if (skipDestructive()) return;
  EntityRegistry.build(core);
  PageRegistry.build(core);
  await Schema.sync();
  const domain = 'admin-prefix-test.example';
  Future<void> clean() => Db.asSystem(() async {
        final c = await Db.connect();
        await c.execute("DELETE FROM domains WHERE domain = 'admin-prefix-test.example'");
        await c.execute("DELETE FROM services WHERE slug = 'adminprefixtest'");
      });
  await clean();
  await Db.asSystem(() async {
    final c = await Db.connect();
    final id = (await c.execute(
            "INSERT INTO services (name, slug, active) VALUES ('Admin prefix', 'adminprefixtest', true) RETURNING id"))
        .first[0] as int;
    await c.execute(Sql.named('INSERT INTO domains (service, domain) VALUES (@u, @d)'), parameters: {'u': id, 'd': domain});
  });
  await Tenants.refresh();

  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) => Engine.guarded(req, () => Engine.handle(req)));
  final client = HttpClient();
  Future<(int, String?)> get(String path) async {
    final z = await client.get('127.0.0.1', server.port, path);
    z.headers.host = domain;
    z.followRedirects = false;
    final r = await z.close();
    await r.drain<void>();
    return (r.statusCode, r.headers.value(HttpHeaders.locationHeader));
  }

  for (final p in ['/admin', '/admin/login']) {
    check('$p on the bare domain → 302 to the panel host', await get(p) == (302, 'https://admin.$domain$p'));
  }
  for (final p in ['/administracja', '/admin-foo', '/admin.txt']) {
    final (code, location) = await get(p);
    check('$p is a front path → 404, no redirect ($code)', code == 404 && location == null);
  }

  client.close(force: true);
  await server.close(force: true);
  await clean();
  await Tenants.refresh();
  print('\nALL PASSED');
  exit(0);
}
