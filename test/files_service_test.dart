// Storage.allowed / Storage.read: plik z magazynu tylko pod domeną usługi z prefiksu klucza — bez bazy i MinIO.
import 'dart:async';
import 'dart:io';

import 'package:ignis/engine/storage.dart';

void check(String description, bool condition) {
  if (!condition) throw AssertionError('NOT PASSED: $description');
  print('  ok — $description');
}

/// Re-runs this file with IGNIS_S3_* pointed at [port] (Storage reads the process environment).
Future<ProcessResult> child(String mode, String port) =>
    Process.run(Platform.resolvedExecutable, ['run', Platform.script.toFilePath(), mode], includeParentEnvironment: false,
        environment: {'IGNIS_S3_HOST': '127.0.0.1', 'IGNIS_S3_PORT': port, 'IGNIS_S3_KEY': 'x', 'IGNIS_S3_SECRET': 'xxxxxxxx',
          'PATH': Platform.environment['PATH'] ?? '', 'HOME': Platform.environment['HOME'] ?? ''});

Future<void> main(List<String> a) async {
  const h = '0123456789abcdef0123456789abcdef';
  if (a.isNotEmpty) {
    Storage.transferDeadline = const Duration(seconds: 1);
    final sw = Stopwatch()..start();
    try {
      // the outer limit makes a missing deadline a failure instead of a hang
      await Storage.read('t3/2026/08/$h.jpg', 3).timeout(const Duration(seconds: 5));
    } catch (e) {
      print('${e.runtimeType}: $e after ${sw.elapsedMilliseconds} ms');
      exit(e is TimeoutException && sw.elapsedMilliseconds < 3000 ? 0 : 1);
    }
    exit(1); // an abandoned request keeps the loop alive, so every path exits
  }
  check('własna usługa', Storage.allowed('t3/2026/08/$h.jpg', 3));
  check('cudza usługa — nie', !Storage.allowed('t3/2026/08/$h.jpg', 4));
  check('t3 nie pasuje do t33', !Storage.allowed('t33/2026/08/$h.jpg', 3));
  check('klucz usługi z domeny platformy — nie', !Storage.allowed('t3/2026/08/$h.jpg', 0));
  check('platforma: t0 i stary klucz bez prefiksu',
      Storage.allowed('t0/2026/08/$h.png', 0) && Storage.allowed('2025/01/$h.png', 0));
  check('stary klucz z domeny usługi — nie', !Storage.allowed('2025/01/$h.png', 3));
  check('zły format — nie', !Storage.allowed('t3/../x', 3) && !Storage.allowed('', 0));
  // SEC-040.3: Storage.read refuses tenant A's key for service B before touching storage
  Object? refused;
  try {
    await Storage.read('t3/2026/08/$h.jpg', 4);
  } catch (e) {
    refused = e;
  }
  check('Storage.read: key of service 3 with service 4 → StorageException ($refused)', refused is StorageException);

  // a storage that accepts TCP and never answers: the wait for the object ends at transferDeadline
  final held = <Socket>[];
  final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  silent.listen((s) {
    held.add(s);
    s.listen((_) {}, onError: (_) {}); // read, never answer
  });
  var r = await child('silent', '${silent.port}');
  for (final s in held) {
    s.destroy();
  }
  await silent.close();
  check('Storage.read on a silent storage → TimeoutException at transferDeadline (${'${r.stdout}${r.stderr}'.trim()})',
      r.exitCode == 0);
  r = await child('port', '90O0');
  check('IGNIS_S3_PORT=90O0 → the error names the variable', '${r.stdout}'.contains('IGNIS_S3_PORT=90O0'));
}
