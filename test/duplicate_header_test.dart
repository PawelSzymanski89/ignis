// A request header sent as two lines (HttpHeaders.value() throws on it) is read joined with ', ' — the
// response is the same as for one line, and no error path ends in an empty 200. No database: technical +
// noDb route over a raw socket (HttpClient folds repeated headers into one line).
// Run: dart run test/duplicate_header_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:ignis/ignis.dart';

import 'registry_helper.dart';

void check(String description, bool condition) {
  if (!condition) throw AssertionError('NOT PASSED: $description');
  print('  ok — $description');
}

class DupPage extends PageEngine {
  @override
  Future<bool> processData() async => respond(200, {'ok': true});
}

Future<void> main() async {
  for (final f in ['lib/engine/engine.dart', 'lib/engine/engine_language.dart']) {
    check('$f reads no request header through headers.value', !File(f).readAsStringSync().contains('headers.value'));
  }

  PageRegistry.build(testRegistry(pages: [
    testPage(const Page('/dup-x', technical: true, noDb: true, methods: ['GET']), DupPage.new),
  ]));
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) => Engine.guarded(req, () => Engine.handle(req)));

  /// (status code, Cache-Control: no-store present, body) of [request] plus the header [lines].
  Future<(int, bool, String)> send(String request, List<String> lines) async {
    final s = await Socket.connect('127.0.0.1', server.port);
    s.write(['$request HTTP/1.1', 'Host: localhost', 'Connection: close', 'Content-Length: 0', ...lines, '', ''].join('\r\n'));
    final raw = await s.cast<List<int>>().transform(latin1.decoder).join().timeout(const Duration(seconds: 5));
    s.destroy();
    final cut = raw.indexOf('\r\n\r\n');
    final head = raw.substring(0, cut).toLowerCase();
    return (int.parse(raw.split(' ')[1]), head.contains('cache-control: no-store'), raw.substring(cut + 4));
  }

  const one = ['Accept-Language: pl, en'], two = ['Accept-Language: pl', 'Accept-Language: en'];
  for (final (what, request, code) in [
    ('page', 'GET /dup-x', 200),
    ('wrong method (error page)', 'POST /dup-x', 405),
    ('broken %-encoding (error page)', 'GET /dup-x?q=%ff', 400),
  ]) {
    final control = await send(request, one), dup = await send(request, two);
    check('$what: one Accept-Language line → $code with a body', control.$1 == code && control.$3.isNotEmpty);
    check('$what: two Accept-Language lines → the same response (${dup.$1})', dup == control);
    if (code != 200) check('$what: the error page is no-store', dup.$2);
  }

  // the health probe refuses any forwarded request — two lines must not turn that 404 into a 500
  final xff1 = await send('GET /dup-x', ['X-Forwarded-For: 203.0.113.7, 10.0.0.1']);
  final xff2 = await send('GET /dup-x', ['X-Forwarded-For: 203.0.113.7', 'X-Forwarded-For: 10.0.0.1']);
  check('two X-Forwarded-For lines → 404 like one line (${xff2.$1})', xff1.$1 == 404 && xff2.$1 == 404);

  await server.close(force: true);
  print('\nALL PASSED');
  exit(0);
}
