import 'dart:async';
import 'dart:io';
import '../../core/json.dart';
import '../../domain/models.dart';
import '../http.dart';

typedef NetworkFileStat = Future<CloudFile> Function();
typedef NetworkFileRead =
    Future<void> Function(
      int start,
      int end,
      Future<void> Function(Stream<List<int>>) consume,
    );

class _NetworkFileAccess {
  _NetworkFileAccess(this.session, this.identity, this.stat, this.read);
  final String session, identity;
  final NetworkFileStat stat;
  final NetworkFileRead read;
  final requests = <RequestScope>{};
  void close() {
    for (final request in requests) {
      request.cancel();
    }
  }
}

/// Per-file, unguessable capabilities keep server passwords out of download URLs.
class NetworkStorageRelay {
  final _files = <String, _NetworkFileAccess>{};
  HttpServer? _server;
  Future<HttpServer>? _opening;
  bool _closed = false;
  Future<HttpServer> _open() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      throw const AppException('连接已关闭');
    }
    _server = server;
    server.listen((request) => unawaited(_serve(request)));
    return server;
  }

  Future<String> file(
    String session,
    String identity,
    NetworkFileStat stat,
    NetworkFileRead read,
  ) async {
    require(!_closed, '连接已关闭');
    final server = _server ?? await (_opening ??= _open());
    require(!_closed, '连接已关闭');
    final existing = _files.entries
        .where(
          (e) => e.value.session == session && e.value.identity == identity,
        )
        .firstOrNull;
    if (existing != null) {
      return 'http://127.0.0.1:${server.port}/${existing.key}';
    }
    final id = newId();
    _files[id] = _NetworkFileAccess(session, identity, stat, read);
    return 'http://127.0.0.1:${server.port}/$id';
  }

  void retainSessions(Set<String> sessions) => _files.removeWhere((_, file) {
    if (sessions.contains(file.session)) return false;
    file.close();
    return true;
  });
  Future<void> _serve(HttpRequest request) async {
    final scope = RequestScope();
    _NetworkFileAccess? file;
    try {
      final access = _files[request.uri.path.substring(1)];
      if (_closed ||
          access == null ||
          request.uri.hasQuery ||
          !{'GET', 'HEAD'}.contains(request.method)) {
        request.response.statusCode = 404;
        return;
      }
      file = access;
      access.requests.add(scope);
      unawaited(
        request.response.done.then<void>(
          (_) => scope.cancel(),
          onError: (Object _) => scope.cancel(),
        ),
      );
      await scope.run(() async {
        final stat = await access.stat();
        final size = stat.size;
        var start = 0, end = size;
        final etag = '"${stat.size}-${Uri.encodeComponent(stat.modifiedAt)}"';
        final range = request.headers.value('range');
        final ifRange = request.headers.value('if-range');
        if (range != null && (ifRange == null || ifRange == etag)) {
          final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
          if (match == null || (match[1]!.isEmpty && match[2]!.isEmpty)) {
            request.response.statusCode = 416;
          } else {
            final first = int.tryParse(match[1]!),
                last = int.tryParse(match[2]!);
            if (first == null) {
              start = (size - (last ?? 0)).clamp(0, size);
            } else {
              start = first;
              end = last == null ? size : (last + 1).clamp(0, size);
            }
            if (start >= end || start < 0) {
              request.response.statusCode = 416;
            } else {
              request.response.statusCode = 206;
              request.response.headers.set(
                'content-range',
                'bytes $start-${end - 1}/$size',
              );
            }
          }
          if (request.response.statusCode == 416) {
            request.response.headers.set('content-range', 'bytes */$size');
            return;
          }
        }
        request.response.headers.set('accept-ranges', 'bytes');
        request.response.headers.set('etag', etag);
        request.response.headers.contentType = ContentType.binary;
        request.response.contentLength = end - start;
        if (request.method == 'GET' && end > start) {
          await access.read(
            start,
            end,
            (stream) => request.response.addStream(stream),
          );
        }
      });
    } catch (_) {
      try {
        request.response.statusCode = 502;
      } catch (_) {
        /* Headers sent. */
      }
    } finally {
      scope.cancel();
      file?.requests.remove(scope);
      try {
        await request.response.close();
      } catch (_) {
        /* Client disconnected. */
      }
    }
  }

  Future<void> close() async {
    _closed = true;
    for (final file in _files.values) {
      file.close();
    }
    _files.clear();
    await _server?.close(force: true);
    try {
      await _opening;
    } catch (_) {
      /* Closed during bind. */
    }
  }
}
