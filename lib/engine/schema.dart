// ============================================================================
//  schema.dart — AUTO-SCHEMA from entity metadata (the equivalent of hibernate.hbm2ddl.auto)
// ----------------------------------------------------------------------------
//  Since EntityRegistry knows the fields of every @Entity anyway, the same source is enough
//  to produce DDL. Instead of writing and deploying migration files, the node at startup
//  BRINGS the schema in line with the classes.
//
//  Modes (env IGNIS_SCHEMA), as in Hibernate:
//    update   — creates missing tables and ADDS missing columns (default)
//    validate — changes nothing, only prints mismatches and stops startup
//    none     — skips everything (when someone else manages the schema)
//
//  ⚠️ DELIBERATE LIMITS (the same as `update` in Hibernate):
//    • does not drop columns or tables — a removed field stays in the database as an orphan,
//    • does not change the type of an existing column,
//    • does not rename (renaming a field = new column + orphaned old one; see migration.dart for the core rename).
//  Such changes are done with manual SQL. On purpose: an automaton that DROPs
//  columns will sooner or later eat production data over a typo in a field.
// ============================================================================

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:postgres/postgres.dart' show Sql; // Sql only — postgres exports its own `Type`

import 'db.dart';
import 'migration.dart';
import 'orm.dart';

class Schema {
  static String _sqlLiteral(Object? v) => switch (v) {
        String s => "'${s.replaceAll("'", "''")}'",
        bool b => b.toString(),
        num n => n.toString(),
        _ => 'NULL',
      };

  /// Column type for a Dart field type. The PK gets `bigserial` (the database assigns the id).
  static String _type(Type t, {required bool pk}) {
    if (pk && (t == int || t.toString() == 'int?')) return 'bigserial PRIMARY KEY';
    final n = t.toString().replaceAll('?', '');
    final sql = switch (n) {
      'int' => 'bigint',
      'double' => 'double precision',
      'bool' => 'boolean', // DEFAULT comes from the field initializer (FieldMeta.defaultValue)
      'DateTime' => 'timestamptz',
      _ => 'text',
    };
    return pk ? '$sql PRIMARY KEY' : sql;
  }

  /// Columns the data layer always filters by. Without an index every
  /// `WHERE service=@s` is a full table scan — milliseconds today, but it grows linearly.
  /// Applied by name only to a table created in this run (empty, so the build is free); an existing table gets
  /// only [_tableIndexes].
  static const _indexed = {
    'service', 'hash', 'message_id', 'path',
    'action', 'target', 'actor',
  };

  /// Indexes of core tables, added also when the table already exists (an upgraded or migrated database). Listed
  /// per table, not by column name alone — the same name may appear in a large app table, where CREATE INDEX at
  /// startup would block writes.
  static const _tableIndexes = {
    // list and cleanup by date; a customer filters by `target`, the list goes by `actor` with the author filter
    'audit_log': ['occurred_at', 'service', 'actor', 'action', 'target'],
    'files': ['service', 'path', 'hash'],
    'folders': ['parent', 'service', 'path'], // parent: folder tree
    'user_packages': ['package_id'], // package holders; the unique index starts with username
    'domains': ['service'],
    'packages': ['service'],
    'settings': ['service'],
    'users': ['service'],
  };

  /// [created]: the table was created in this run.
  static Future<void> _indexes(EntityMeta m, dynamic c, String mode, {bool created = false}) async {
    if (mode == 'validate') return; // a missing index is not a schema mismatch
    final tableIndexCols = _tableIndexes[m.table] ?? const [];
    for (final f in m.fields
        .where((f) => f.name != m.pk && ((created && _indexed.contains(f.name)) || tableIndexCols.contains(f.name)))) {
      await c.execute('CREATE INDEX IF NOT EXISTS "${m.table}_${f.name}_idx" '
          'ON "${m.table}" ("${f.name}")');
    }
  }

  // ─────────────────────────── RLS ───────────────────────────
  //  The last line of tenant isolation. The `service=@s` filter in queries stays
  //  the first one — RLS is there to catch what the code misses, not to replace diligence.
  //
  //  The policy reads `ignis.service` (set by `Db.inContext` locally in the request
  //  transaction, or by `Db.asSystem`). FAIL-CLOSED:
  //    • missing / empty / garbage — 0 rows (a forgotten context shows nothing),
  //    • '*'            — system context (seed, schema, CLI, cleanup): full access,
  //    • '0'            — platform panel: full access (it manages everyone),
  //    • a number       — only that service's rows.
  //
  //  The app role OWNS the tables, and the owner bypasses RLS by default —
  //  hence FORCE. Without it the policies would look enabled and do nothing.

  static const _policyName = 'ignis_tenant';

  /// Policy from before the GUC rename. It MUST go: permissive policies are combined with OR,
  /// and the old one reads a GUC that is no longer set (NULL = full access) and would disable isolation.
  static const _legacyPolicies = ['ccms_tenant', 'ignis_tenant_odczyt'];

  static const _ctx = "current_setting('ignis.service', true)";

  /// App tenant of [Entity.tenantColumn] tables ([Db.asTenant]); NULL when unset or reset ('' after a local set).
  static const _tenant = "nullif(current_setting('ignis.tenant', true), '')";

  /// Context as a number or NULL — CASE, because `'*'::int` would break the query.
  static const _service = "CASE WHEN $_ctx ~ '^[0-9]+\$' THEN $_ctx::int END";

  /// Read policy added to the shared one (write + read). Permissive policies are combined with OR.
  static const _readPolicy = 'ignis_tenant_read';
  static const readPolicy = _readPolicy;

  /// Whether the entity's table gets row-level security (a policy from [_policy]).
  static bool rlsScoped(EntityMeta m) => _policy(m) != null;

  /// (read, write) for a table, or null — a table without service data. Writing is STRICT:
  /// read exceptions (platform accounts, platform entries about the service) do not give the right to
  /// change or forge them from a service context (SEC-A-3). Grant tables have no
  /// `service` column — they belong to a service through the account and the package.
  static (String, String)? _policy(EntityMeta m) {
    final t = '"${m.table}"';
    if (m.tenantColumn case final col?) {
      if (!m.fields.any((f) => f.name == col)) throw StateError('${m.table}: tenantColumn "$col" is not a field');
      // ::text — one GUC for text and int columns; NULL (no tenant) never matches
      final own = '"$col"::text = $_tenant';
      return (own, own);
    }
    const own = 'service = $_service';
    final account = 'EXISTS (SELECT 1 FROM users u WHERE u.username = $t.username AND u.service = $_service)';
    final package = 'EXISTS (SELECT 1 FROM packages p WHERE p.id = $t.package_id AND p.service = $_service)';
    return switch (m.table) {
      // no exception for platform accounts: RLS does not cut columns, and operators' pass_hash and totp must not
      // be reachable from a service context; UNIQUE(username) sees all rows anyway
      'users' => (own, own),
      // a service sees platform entries about its site
      'audit_log' => ('$own OR target = $_service', own),
      'user_packages' => (account, '$account AND $package'),
      'user_permissions' => (account, account),
      'package_permissions' => (package, package),
      // a service sees its own row (space limit, name); only the platform changes it
      'services' => ('id = $_service', 'false'),
      _ when m.fields.any((f) => f.name == 'service') => (own, own),
      _ => null,
    };
  }

  /// (read, write, fingerprint) of a table's policies, or null. The fingerprint of the conditions goes into the policy comment:
  /// Postgres rewrites the expression text, so we compare the fingerprint, not the text. A matching state = we touch
  /// nothing (no ACCESS EXCLUSIVE on every startup; PERF-A-3).
  static (String, String, String)? _conditions(EntityMeta m) {
    final fieldsCount = _policy(m);
    if (fieldsCount == null) return null;
    // tenant tables: only the system context sees all ('0' is the platform panel of services, not of app tenants)
    final full = m.tenantColumn != null ? "$_ctx = '*'" : "$_ctx IN ('*', '0')";
    final (read, stored) = ('$full OR ${fieldsCount.$1}', '$full OR ${fieldsCount.$2}');
    return (read, stored, 'ignis:${sha256.convert(utf8.encode('$read\n$stored'))}');
  }

  /// Enables RLS on a table: a FOR ALL policy with a strict write condition and FOR SELECT
  /// with the read condition. '*' (system) and '0' (platform) — full access.
  static Future<void> _rls(EntityMeta m, dynamic c, String mode) async {
    if (mode == 'validate') return;
    final w = _conditions(m);
    if (w == null) return;
    final (read, stored, fingerprint) = w;
    final present = await c.execute(
        Sql.named('''SELECT c.relrowsecurity AND c.relforcerowsecurity,
                            (SELECT string_agg(p.polname || '=' || coalesce(obj_description(p.oid, 'pg_policy'), ''), ',' ORDER BY p.polname)
                             FROM pg_policy p WHERE p.polrelid = c.oid)
                     FROM pg_class c WHERE c.oid = to_regclass(@t)'''),
        parameters: {'t': '"${m.table}"'});
    final expected = ([_policyName, _readPolicy]..sort()).map((n) => '$n=$fingerprint').join(',');
    if (present.isNotEmpty && present.first[0] == true && present.first[1] == expected) {
      return;
    }
    // no try: a node without the last line of isolation must not start (SEC-A-4). In a transaction:
    // no request lands in the moment between DROP and CREATE (a table without policies = 0 rows).
    await c.runTx((tx) async {
      await tx.execute('ALTER TABLE "${m.table}" ENABLE ROW LEVEL SECURITY');
      await tx.execute('ALTER TABLE "${m.table}" FORCE ROW LEVEL SECURITY');
      for (final n in [..._legacyPolicies, _policyName, _readPolicy]) {
        await tx.execute('DROP POLICY IF EXISTS $n ON "${m.table}"');
      }
      await tx.execute('CREATE POLICY $_policyName ON "${m.table}" USING ($stored) WITH CHECK ($stored)');
      await tx.execute('CREATE POLICY $_readPolicy ON "${m.table}" FOR SELECT USING ($read)');
      for (final n in [_policyName, _readPolicy]) {
        await tx.execute("COMMENT ON POLICY $n ON \"${m.table}\" IS '$fingerprint'");
      }
    });
  }

  /// RLS mismatches in the database: a table under isolation without ENABLE/FORCE or without the full set
  /// of policies, with a foreign policy (permissive ones are combined with OR and would open access), or with a policy
  /// whose fingerprint does not match the conditions in code (old version, manual swap via DROP/CREATE).
  /// Checked in EVERY mode, also `validate` and `none` — any mismatch stops startup.
  static Future<List<String>> checkRls(dynamic c) async {
    final errors = <String>[];
    // FORCE does not bind a superuser or a role with BYPASSRLS — the policies would exist but stop nobody
    final role = await c.execute('SELECT current_user::text, rolsuper OR rolbypassrls FROM pg_roles WHERE rolname = current_user');
    if (role.isNotEmpty && role.first[1] == true) {
      errors.add('role "${role.first[0]}" is a superuser or has BYPASSRLS — RLS does not apply to it; '
          'set IGNIS_DB_USER to a regular role (table owner, NOSUPERUSER NOBYPASSRLS)');
    } else {
      // a member (also NOINHERIT, also through other roles) can SET ROLE to such a role and leave RLS behind
      final via = await c.execute("SELECT string_agg(rolname::text, ', ' ORDER BY rolname) FROM pg_roles "
          "WHERE (rolsuper OR rolbypassrls) AND rolname <> current_user AND pg_has_role(current_user, oid, 'MEMBER')");
      if (via.first[0] != null) {
        errors.add('role "${role.isEmpty ? '?' : role.first[0]}" is a member of superuser / BYPASSRLS role(s) '
            '${via.first[0]} — SET ROLE escapes RLS; revoke the membership (REVOKE <role> FROM <IGNIS_DB_USER>)');
      }
    }
    for (final name in EntityRegistry.names) {
      final m = EntityRegistry.byName(name);
      final w = _conditions(m);
      if (w == null) continue;
      final r = await c.execute(
          Sql.named('''SELECT c.relrowsecurity AND c.relforcerowsecurity,
                              array(SELECT p.polname::text FROM pg_policy p WHERE p.polrelid = c.oid ORDER BY 1),
                              array(SELECT coalesce(obj_description(p.oid, 'pg_policy'), '')
                                    FROM pg_policy p WHERE p.polrelid = c.oid ORDER BY p.polname)
                       FROM pg_class c WHERE c.oid = to_regclass(@t)'''),
          parameters: {'t': '"${m.table}"'});
      if (r.isEmpty) continue; // a missing table is reported by validate separately
      final policies = (r.first[1] as List).cast<String>().toSet();
      if (r.first[0] != true) errors.add('${m.table}: RLS disabled or without FORCE');
      if (!policies.containsAll({_policyName, _readPolicy}) || policies.length != 2) {
        errors.add('${m.table}: policies ${policies.join(', ')} (expected $_policyName, $_readPolicy)');
      } else if (!(r.first[2] as List).every((o) => o == w.$3)) {
        errors.add('${m.table}: policy conditions do not match the code (fingerprint ≠ ${w.$3})');
      }
    }
    return errors;
  }

  /// Whether `current_user` owns any engine table, or is a member of a role that does — directly or through
  /// other roles, also NOINHERIT (SET ROLE to the owner, then change or drop the RLS policies).
  static Future<bool> _ownsTables(dynamic c) async {
    final tables = [for (final n in EntityRegistry.names) EntityRegistry.byName(n).table];
    final r = await c.execute(
        Sql.named('''SELECT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                     WHERE n.nspname = current_schema() AND c.relname = ANY(string_to_array(@t, ','))
                       AND pg_has_role(current_user, c.relowner, 'MEMBER'))'''),
        parameters: {'t': tables.join(',')});
    return r.first[0] == true;
  }

  /// Session advisory lock of the start-up (one key for [sync], `Seed.seed` and `Ignis.start`): nodes starting at
  /// once would otherwise race on CREATE TABLE / ADD COLUMN and on the initial admin account. `Ignis.start` holds
  /// it once around sync + seed, so no node sees a half-initialized database between the two.
  static const startLock = 0x49676e73;

  /// How long to wait for [startLock] before giving up (a stuck migration holding it should not hang every start).
  static Duration startLockWait = const Duration(minutes: 5);

  /// [body] in a system session holding [startLock]. Nested calls (sync and seed inside `Ignis.start`) share the
  /// connection and re-enter the lock at once. An error from [body] is not masked by a failed unlock.
  static Future<T> underStartLock<T>(Future<T> Function() body) => Db.asSystemSession(() async {
        final c = await Db.connect();
        await _acquireStartLock(c);
        try {
          return await body();
        } finally {
          try {
            await c.execute('SELECT pg_advisory_unlock($startLock)');
          } catch (e) {
            // the session ends with the connection anyway; the error of [body] (if any) is the one to report
            stderr.writeln('Ignis: releasing the start-up lock — $e');
          }
        }
      });

  /// `pg_try_advisory_lock` in a loop, so a long wait is logged and bounded (over [startLockWait] → [StateError]).
  static Future<void> _acquireStartLock(DbSession c) async {
    final deadline = DateTime.now().add(startLockWait);
    var announced = false;
    while ((await c.execute('SELECT pg_try_advisory_lock($startLock)')).first[0] != true) {
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('waited over ${startLockWait.inSeconds} s for the start-up lock ($startLock) — another node '
            'or session holds it (a stuck migration?); the node will not start');
      }
      if (!announced) {
        stdout.writeln('Ignis: waiting for start-up lock (another node is migrating or seeding)');
        announced = true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  /// `IGNIS_SCHEMA` from [env]: unset or empty → `update`; `update`, `validate`, `none` as given; anything else →
  /// [StateError] — a typo must not run as an unnamed mode (DDL like update, but without the migrations).
  static String mode(Map<String, String> env) {
    final v = env['IGNIS_SCHEMA'] ?? '';
    if (v == '') return 'update';
    if (const {'update', 'validate', 'none'}.contains(v)) return v;
    throw StateError('IGNIS_SCHEMA must be empty, update, validate or none, got "$v" — the node will not start');
  }

  /// Brings the database schema in line with the @Entity classes.
  static Future<void> sync() async {
    final mode = Schema.mode(Platform.environment);
    final requireRuntimeRole = Platform.environment['IGNIS_REQUIRE_RUNTIME_ROLE'] ?? '';
    if (requireRuntimeRole != '' && requireRuntimeRole != '1') {
      throw StateError('IGNIS_REQUIRE_RUNTIME_ROLE must be empty or 1, got "$requireRuntimeRole" — the node will not start');
    }
    await underStartLock(() async {
      final c = await Db.connect();
      // before the sync: a refused node must not migrate first
      if (requireRuntimeRole == '1' && await _ownsTables(c)) {
        throw StateError('IGNIS_REQUIRE_RUNTIME_ROLE=1, but the database role owns the engine tables — run this node '
            'on a runtime role with DML grants only and IGNIS_SCHEMA=validate (tool/runtime_role.sql, SECURITY.md, '
            '"Runtime database role"); the migrating node runs without IGNIS_REQUIRE_RUNTIME_ROLE');
      }
      if (mode != 'none') await _sync(mode);
      if (mode != 'update' && await _ownsTables(c)) {
        stdout.writeln('Ignis: the database role owns the engine tables, but IGNIS_SCHEMA=$mode — a node that does not '
            'migrate should run on a role with DML grants only, so a compromised node cannot ALTER/DROP RLS policies '
            '(SECURITY.md, "Runtime database role").');
      }
      final rls = await checkRls(c);
      if (rls.isNotEmpty) {
        throw StateError('RLS does not match the code — the node will not start without service isolation:\n  • ${rls.join('\n  • ')}');
      }
    });
  }

  static Future<void> _sync(String mode) async {

    final c = await Db.connect();
    final mismatches = <String>[];
    if (mode == 'update') await Migration.run(c);

    for (final name in EntityRegistry.names) {
      final m = EntityRegistry.byName(name);

      final exists = (await c.execute(
        Sql.named('SELECT to_regclass(@t) IS NOT NULL'),
        // quoted: to_regclass folds an unquoted name to lower case and misses a mixed-case table
        parameters: {'t': '"${m.table}"'},
      )).first[0] as bool;

      String column(FieldMeta f) {
        // `String realm = 'staff'` in the class gives `DEFAULT 'staff'` in DDL, so adding a column
        // to an existing table does not leave NULLs in the rows
        final def = f.defaultValue;
        final pk = f.name == m.pk;
        final d = (!pk && def != null) ? ' NOT NULL DEFAULT ${_sqlLiteral(def)}' : '';
        return '"${f.name}" ${_type(f.type, pk: pk)}$d';
      }

      if (!exists) {
        final columns = m.fields.map(column).join(', ');
        final uniqueClause = m.unique
            .map((u) => ', UNIQUE (${u.map((k) => '"$k"').join(', ')})')
            .join();
        if (mode == 'validate') {
          mismatches.add('missing table ${m.table}');
          continue;
        }
        await c.execute('CREATE TABLE "${m.table}" ($columns$uniqueClause)');
        stdout.writeln('  + table ${m.table} (${m.fields.length} columns)');
        // ponytail: not one transaction with CREATE TABLE — a start killed right here leaves an app table without
        // its by-name indexes (add them by hand); wrap both in runTx if that ever happens
        await _indexes(m, c, mode, created: true);
        continue;
      }

      // the table exists — check for missing columns
      final hasColumns = (await c.execute(
        Sql.named('SELECT column_name FROM information_schema.columns WHERE table_schema = current_schema() AND table_name=@t'),
        parameters: {'t': m.table},
      )).map((r) => r[0] as String).toSet();

      for (final f in m.fields.where((f) => !hasColumns.contains(f.name))) {
        if (mode == 'validate') {
          mismatches.add('${m.table}: missing column ${f.name}');
          continue;
        }
        await c.execute('ALTER TABLE "${m.table}" ADD COLUMN ${column(f)}');
        stdout.writeln('  + column ${m.table}.${f.name}');
      }

      // A UNIQUE added to the class AFTER the table was created would not appear by itself —
      // and without it ON CONFLICT has nothing to attach to and the write fails
      // only in production. We add missing ones; differing ones are not dropped,
      // because automatically removing constraints is the shortest road to duplicates.
      final hasUniques = (await c.execute(
        Sql.named('''SELECT pg_get_constraintdef(oid) FROM pg_constraint
                     WHERE contype='u' AND conrelid = @t::regclass'''),
        parameters: {'t': '"${m.table}"'},
      )).map((r) => r[0] as String).toSet();

      for (final u in m.unique) {
        final def = 'UNIQUE (${u.join(', ')})';
        if (hasUniques.any((d) => d.replaceAll('"', '') == def)) continue;
        if (mode == 'validate') {
          mismatches.add('${m.table}: missing constraint $def');
          continue;
        }
        try {
          await c.execute('ALTER TABLE "${m.table}" ADD '
              'UNIQUE (${u.map((k) => '"$k"').join(', ')})');
          stdout.writeln('  + unique ${m.table} $def');
        } catch (e) {
          // the data already breaks the new constraint — a decision for a human
          stdout.writeln('  ! ${m.table}: cannot add $def — $e');
        }
      }

      await _indexes(m, c, mode);

      // columns in the database that are not in the class — only reported
      final orphaned = hasColumns.difference(m.fields.map((f) => f.name).toSet());
      if (orphaned.isNotEmpty) {
        stdout.writeln('  ! ${m.table}: columns without a class field: '
            '${orphaned.join(', ')} (kept — drop them by hand if unneeded)');
      }
    }

    // RLS after all tables: the policies of grant tables reach into `users` and `packages`
    for (final name in EntityRegistry.names) {
      await _rls(EntityRegistry.byName(name), c, mode);
    }

    if (mismatches.isNotEmpty) {
      stderr.writeln('IGNIS_SCHEMA=validate — the schema does not match the classes:');
      for (final r in mismatches) {
        stderr.writeln('  • $r');
      }
      exit(1);
    }
  }
}
