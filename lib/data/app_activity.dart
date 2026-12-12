import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/json.dart';
import '../domain/backend_endpoints.dart';
import 'installation_identity.dart';
import 'state_store.dart';

typedef ActivitySender =
    Future<String?> Function(String identity, String platform);

/// Optional daily report. No work is awaited by the first frame or foreground UI.
class AppActivity {
  AppActivity(
    this.store, {
    required this.platform,
    this.enabled = true,
    this.clock = DateTime.now,
    this.delay = const Duration(seconds: 3),
    this.timeout = const Duration(seconds: 4),
    this.endpoint = buildUrl,
    this.allowed,
    ActivitySender? send,
  }) : _sendOverride = send;

  static const buildUrl = String.fromEnvironment(
    'RESOURCE_SEARCH_URL',
    defaultValue: BackendEndpoints.search,
  );
  static const platforms = {'android', 'ios', 'windows', 'macos', 'linux'};
  final StateStore store;
  final String platform, endpoint;
  final bool enabled;
  final DateTime Function() clock;
  final Duration delay, timeout;
  final Future<bool> Function()? allowed;
  final ActivitySender? _sendOverride;
  Timer? _timer;
  HttpClient? _client;
  bool _foreground = false, _busy = false, _closed = false;
  DateTime? _attemptedAt;
  String? _acknowledgedDay;

  static String day(DateTime now) => now
      .toUtc()
      .add(const Duration(hours: 8))
      .toIso8601String()
      .substring(0, 10);

  void setForeground(bool value) {
    _foreground = value;
    if (!value) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (_closed ||
        !enabled ||
        !platforms.contains(platform) ||
        _busy ||
        _timer != null) {
      return;
    }
    final now = clock();
    if ((_acknowledgedDay ?? store.data.str('appActivityDay')) == day(now)) {
      return;
    }
    // No retry loop. Re-entry can retry at most once every five minutes.
    if (_attemptedAt != null &&
        now.difference(_attemptedAt!) < const Duration(minutes: 5)) {
      return;
    }
    _timer = Timer(delay, () {
      _timer = null;
      unawaited(_report());
    });
  }

  Future<void> _report() async {
    if (_closed || !_foreground || _busy) return;
    _busy = true;
    _attemptedAt = clock();
    try {
      if (allowed != null && !await allowed!().timeout(timeout)) return;
      final identity = InstallationIdentity.forStore(store);
      await identity.persist();
      if (_closed || !_foreground) return;
      final ack = await (_sendOverride ?? _send)(
        identity.value,
        platform,
      ).timeout(timeout);
      if (_closed ||
          ack == null ||
          !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(ack)) {
        return;
      }
      // Save the server's accepted day. If midnight passed in flight, a future
      // foreground entry can report the new day instead of suppressing it.
      _acknowledgedDay = ack;
      // Only failed attempts need a cooldown; a successful day already dedupes
      // entries and must not delay the first foreground entry after midnight.
      _attemptedAt = null;
      await store.change<void>((data) => data['appActivityDay'] = ack);
    } catch (_) {
      // Statistics never show an error or include request data in diagnostics.
    } finally {
      _client?.close(force: true);
      _client = null;
      _busy = false;
    }
  }

  Future<String?> _send(String identity, String platform) async {
    final uri = Uri.parse(
      '${endpoint.replaceFirst(RegExp(r'/+$'), '')}/api/v1/client/activity',
    );
    if (uri.scheme != 'https' &&
        !(uri.scheme == 'http' &&
            const {'127.0.0.1', 'localhost', '::1'}.contains(uri.host))) {
      return null;
    }
    final client = HttpClient()..connectionTimeout = timeout;
    _client = client;
    final request = await client.postUrl(uri);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.add(
      utf8.encode(
        jsonEncode({'installation_id': identity, 'platform': platform}),
      ),
    );
    final response = await request.close();
    if (response.statusCode != 200) return null;
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 1024) return null;
      bytes.addAll(chunk);
    }
    final value = jsonDecode(utf8.decode(bytes));
    return value is Map && value['success'] == true && value['day'] is String
        ? value['day'] as String
        : null;
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    _timer = null;
    _client?.close(force: true);
    _client = null;
  }
}
