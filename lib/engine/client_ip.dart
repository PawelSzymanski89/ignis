// ============================================================================
//  client_ip.dart — client address for attempt limits and the audit log
// ----------------------------------------------------------------------------
//  Everyone along the way appends to X-Forwarded-For, so its FIRST entry is written by the
//  client itself. We trust the header only when the connection came from our
//  proxy (IGNIS_TRUSTED_PROXIES), and take the first entry from the right outside the proxies.
// ============================================================================

import 'dart:io';
import 'dart:typed_data';

/// Trusted proxies from `IGNIS_TRUSTED_PROXIES` (IPs or CIDRs, comma-separated; `none` — no proxy).
final List<String> trustedProxies = parseTrustedProxies(Platform.environment['IGNIS_TRUSTED_PROXIES'] ?? '');

List<String> parseTrustedProxies(String raw) => raw.trim().toLowerCase() == 'none'
    ? const []
    : raw.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

/// Why [entry] is not a usable proxy address (an IP, or a CIDR with a prefix of 1…32 / 1…128), or null when it is.
/// A /0 would trust every client's X-Forwarded-For; a host name or a typo would silently trust nobody.
String? trustedProxyEntryError(String entry) {
  final [network, ...rest] = entry.split('/');
  final b = _bytes(network);
  if (b == null || rest.length > 1) return '`$entry` is not an IP address or CIDR';
  if (rest.isEmpty) return null;
  final bits = int.tryParse(rest.first);
  if (bits == null || bits < 0 || bits > b.length * 8) return '`$entry` has an invalid prefix length';
  if (bits == 0) return '`$entry` would trust X-Forwarded-For from every address';
  return null;
}

/// Warning for the operator when [xff] came from a proxy on a private/loopback network and [trusted] is empty:
/// all clients then have the proxy address, so 30 bad sign-in attempts lock sign-in for everyone,
/// and the audit log records the proxy address. Null — all is well. Once per process ([clientAddress]).
String? proxyWarning(String connection, String? xff, List<String> trusted) {
  if (trusted.isNotEmpty || xff == null || xff.trim().isEmpty) return null;
  final a = InternetAddress.tryParse(connection.startsWith('::ffff:') ? connection.substring(7) : connection);
  if (a == null || !(a.isLoopback || _private(a))) return null;
  return 'Ignis WARNING: X-Forwarded-For from $connection, but IGNIS_TRUSTED_PROXIES is empty — all clients '
      'have the proxy address: sign-in limits block everyone at once, the audit log records the proxy address. '
      'Set IGNIS_TRUSTED_PROXIES=$connection (or the CIDR of the proxy network).';
}

bool _warned = false;

bool _private(InternetAddress a) {
  final b = a.rawAddress;
  if (a.type == InternetAddressType.IPv4) {
    return b[0] == 10 || (b[0] == 172 && b[1] & 0xf0 == 16) || (b[0] == 192 && b[1] == 168) || (b[0] == 100 && b[1] & 0xc0 == 64);
  }
  return b[0] & 0xfe == 0xfc || a.isLinkLocal; // ULA fc00::/7, fe80::/10
}

/// Client address: [connection] (socket address), and when that is a trusted proxy —
/// the first [xff] entry from the right outside [trusted]; when every entry is trusted — the leftmost one
/// (the farthest hop). So [trusted] lists proxies only, never a network clients are in: whoever connects
/// from a trusted address writes their own client address.
String clientAddress(String connection, String? xff, List<String> trusted) {
  if (!_warned) {
    final o = proxyWarning(connection, xff, trusted);
    if (o != null) {
      _warned = true;
      stderr.writeln(o);
    }
  }
  if (!_trusted(connection, trusted)) return connection;
  final entries = (xff ?? '').split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  for (final w in entries.reversed) {
    if (!_trusted(w, trusted)) return w;
  }
  return entries.isEmpty ? connection : entries.first;
}

/// Whether a technical route (health probe) may answer: a socket from loopback or from a trusted
/// proxy and without [xff] — a client request forwarded by the proxy carries XFF, the proxy's probe does not.
/// The Host header is written by the client, so it decides nothing here.
bool probeAllowed(String connection, String? xff, List<String> trusted) {
  if (xff != null && xff.trim().isNotEmpty) return false;
  final a = InternetAddress.tryParse(connection.startsWith('::ffff:') ? connection.substring(7) : connection);
  return (a?.isLoopback ?? false) || _trusted(connection, trusted);
}

/// Address for attempt-limit keys: IPv6 truncated to /64 (what one subscriber gets — the full address
/// gave them 2^64 fresh counters), IPv4 in canonical form, non-addresses unchanged. One client → one key
/// in every spelling: IPv4-mapped (`::ffff:10.0.0.1` — what a dual-stack socket reports — or `::FFFF:a00:1`)
/// counts as plain IPv4, the zone (`%eth0`), `[…]` and a port (`1.2.3.4:5678`, `[::1]:443` from some proxies) are dropped.
String rateLimitAddress(String ip) {
  final a = _canonicalBytes(ip);
  if (a == null) return ip;
  if (a.length == 4) return InternetAddress.fromRawAddress(Uint8List.fromList(a)).address;
  final b = [...a.take(8), ...List.filled(8, 0)];
  return '${InternetAddress.fromRawAddress(Uint8List.fromList(b)).address}/64';
}

List<int>? _canonicalBytes(String ip) {
  var s = ip.trim();
  final v4port = RegExp(r'^(\d+\.\d+\.\d+\.\d+):\d+$').firstMatch(s);
  if (v4port != null) s = v4port.group(1)!;
  final bracket = RegExp(r'^\[([^\]]+)\](:\d+)?$').firstMatch(s);
  if (bracket != null) s = bracket.group(1)!;
  final zone = s.indexOf('%');
  if (zone > 0) s = s.substring(0, zone);
  return _bytes(s);
}

bool _trusted(String ip, Iterable<String> trusted) {
  final a = _bytes(ip);
  if (a == null) return false;
  for (final z in trusted) {
    final [network, ...rest] = z.split('/');
    final b = _bytes(network);
    if (b == null || b.length != a.length) continue;
    final bits = rest.isEmpty ? a.length * 8 : int.tryParse(rest.first) ?? -1;
    if (bits < 0 || bits > a.length * 8) continue;
    if (_prefix(a, b, bits)) return true;
  }
  return false;
}

/// Address bytes; IPv4-mapped (`::ffff:0:0/96` in any spelling) as the 4 bytes of the IPv4 address.
List<int>? _bytes(String ip) {
  final b = InternetAddress.tryParse(ip)?.rawAddress;
  if (b == null) return null;
  // a zoned spelling stays IPv6: `::ffff:10.0.0.1%x` must not pass for the trusted proxy 10.0.0.1
  final mapped = b.length == 16 && b.take(10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
  return mapped && !ip.contains('%') ? b.sublist(12) : b;
}

bool _prefix(List<int> a, List<int> b, int bits) {
  for (var i = 0; i < bits; i++) {
    final m = 0x80 >> (i % 8);
    if ((a[i ~/ 8] & m) != (b[i ~/ 8] & m)) return false;
  }
  return true;
}
