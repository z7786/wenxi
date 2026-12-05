import 'dart:async';
import 'dart:convert';
import '../../core/json.dart';
import '../../domain/auth.dart';
import '../../domain/models.dart';
import '../../domain/network_storage.dart';
import '../../domain/uploads.dart';
import '../http.dart';
import '../uploads/upload_concurrency.dart';
import 'personal_cloud.dart';
import 'network_storage_client.dart';
import 'network_storage_relay.dart';

typedef NetworkClientFactory =
    NetworkStorageClient Function(
      NetworkStorageLocation location,
      Credential credential,
      String password,
    );

class NetworkStorageConnector extends PersonalCloudConnector {
  NetworkStorageConnector(this.platform, {NetworkClientFactory? factory})
    : factory =
          factory ??
          (platform == CloudPlatform.smb
              ? SmbStorageClient.new
              : FtpStorageClient.new);
  @override
  final CloudPlatform platform;
  final NetworkClientFactory factory;
  final _relay = NetworkStorageRelay();
  final _passwords = <String, String>{};
  final _connecting = <String>{};
  final _active = <NetworkStorageClient, String>{};
  final _slots = UploadWorkLimiter(4);
  bool _closed = false;
  bool hasPassword(Credential c) =>
      c.field('rememberPassword') == 'true' ||
      _passwords.containsKey(c.field('sessionId'));
  String password(Credential c) => c.field('rememberPassword') == 'true'
      ? c.field('password')
      : _passwords[c.field('sessionId')] ??
            (throw AccountLoginRequired(
              '请重新连接 ${platform.shortName}，登录密码未保存在本机',
            ));
  void retainSessions(Iterable<Credential> credentials) {
    final ids = {
      ...credentials.map((c) => c.field('sessionId')),
      ..._connecting,
    };
    _passwords.removeWhere((id, _) => !ids.contains(id));
    _relay.retainSessions(ids);
    for (final entry in _active.entries.toList()) {
      if (!ids.contains(entry.value)) entry.key.abort();
    }
  }

  void finishConnection(Credential c, {required bool saved}) {
    _connecting.remove(c.field('sessionId'));
    if (!saved) _passwords.remove(c.field('sessionId'));
  }

  NetworkStorageLocation location(BrowseSession s, Credential c) {
    personal(s);
    final location = NetworkStorageLocation(c.primary, platform);
    require(
      s.meta('networkRoot').isEmpty || s.meta('networkRoot') == location.base,
      '服务器地址已变化，请重新选择目录',
    );
    return location;
  }

  Future<T> use<T>(
    Credential c,
    Future<T> Function(NetworkStorageClient) action, {
    String? secret,
  }) => _slots.run(() async {
    RequestScope.checkpoint();
    require(!_closed, '服务器连接已关闭');
    final client = factory(
      NetworkStorageLocation(c.primary, platform),
      c,
      secret ?? password(c),
    );
    _active[client] = c.field('sessionId');
    var done = false;
    RequestScope.current?.whenCancel.then((_) {
      if (!done) client.abort();
    });
    try {
      await RequestScope.cancellable(client.connect());
      final result = await RequestScope.cancellable(action(client));
      RequestScope.checkpoint();
      return result;
    } on AppException {
      rethrow;
    } catch (_) {
      RequestScope.checkpoint();
      throw AppException('${platform.shortName} 操作失败，请检查服务器、共享目录、账号权限和网络');
    } finally {
      done = true;
      _active.remove(client);
      await client.close();
    }
  });
  Future<LoginResult> connect(Credential c, String secret) async {
    _connecting.add(c.field('sessionId'));
    try {
      await use(c, (client) => client.list('/'), secret: secret);
      RequestScope.checkpoint();
      if (c.field('rememberPassword') != 'true') {
        _passwords[c.field('sessionId')] = secret;
      }
      return LoginResult(c, CloudAccount(c.label));
    } catch (_) {
      _connecting.remove(c.field('sessionId'));
      rethrow;
    }
  }

  Future<void> test(Credential c, String secret) async {
    final root = NetworkStorageLocation(c.primary, platform);
    final name = '.asterlink-test-${newId()}.txt', bytes = utf8.encode(newId());
    final id = root.child('/', name);
    var verified = false;
    try {
      await use(c, (client) async {
        await client.list('/');
        await client.write(
          id,
          UploadFile(
            name: name,
            size: bytes.length,
            read: (start, end) => Stream.value(bytes.sublist(start, end)),
          ),
          (_) {},
        );
      }, secret: secret);
      final received = <int>[];
      await use(
        c,
        (client) => client.read(id, 0, bytes.length, (stream) async {
          await for (final chunk in stream) {
            received.addAll(chunk);
          }
        }),
        secret: secret,
      );
      require(base64Encode(received) == base64Encode(bytes), '服务器回读内容不一致');
      verified = true;
    } finally {
      try {
        await use(
          c,
          (client) => client.delete(id, directory: false),
          secret: secret,
        );
      } catch (_) {
        if (verified) rethrow;
      }
    }
  }

  @override
  Future<CloudAccount> account(Credential c) async {
    await use(c, (client) => client.list('/'));
    return CloudAccount(c.label);
  }

  @override
  Future<BrowseSession> openPersonal(Credential c) async {
    password(c);
    return BrowseSession(
      platform: platform,
      mode: BrowseMode.personal,
      title: c.label,
      rootId: '/',
      metadata: {
        'networkRoot': NetworkStorageLocation(c.primary, platform).base,
      },
    );
  }

  @override
  Future<List<CloudFile>> list(BrowseSession s, String parent, Credential? c) {
    require(c != null, '请先连接服务器');
    location(s, c!).parts(parent);
    return use(c, (client) => client.list(parent));
  }

  Future<CloudFile> _stat(
    NetworkStorageClient client,
    NetworkStorageLocation root,
    String id,
  ) async =>
      (await client.list(
        root.parent(id),
      )).where((f) => f.id == id && !f.isDirectory).firstOrNull ??
      (throw const AppException('远程文件已移动或删除'));
  @override
  Future<DownloadSpec> download(
    BrowseSession s,
    CloudFile file,
    Credential? c,
  ) async {
    require(c != null && !file.isDirectory, '请选择文件');
    final root = location(s, c!);
    root.parts(file.id);
    final url = await _relay.file(
      c.field('sessionId'),
      file.id,
      () => use(c, (client) => _stat(client, root, file.id)),
      (start, end, consume) =>
          use(c, (client) => client.read(file.id, start, end, consume)),
    );
    return DownloadSpec(
      url: url,
      fileName: file.name,
      expectedSize: file.size,
      maxPlaybackConnections: 2,
    );
  }

  Future<void> _absent(
    NetworkStorageClient client,
    String parent,
    String name,
  ) async => require(
    !(await client.list(
      parent,
    )).any((f) => f.name.toLowerCase() == name.toLowerCase()),
    '目标目录已有同名项目，请先更名',
  );
  @override
  Future<CloudFile> createFolder(
    BrowseSession s,
    String parent,
    String name,
    Credential c,
  ) async {
    final id = location(s, c).child(parent, name);
    return use(c, (client) async {
      await _absent(client, parent, name);
      await client.mkdir(id);
      return CloudFile(id: id, name: name, parentId: parent, isDirectory: true);
    });
  }

  @override
  Future<CloudFile> upload(
    BrowseSession s,
    String parent,
    UploadFile source,
    Credential c, {
    UploadProgressCallback? onProgress,
  }) async {
    final root = location(s, c), id = root.child(parent, source.name);
    final temporary = root.child(parent, '.asterlink-${newId()}.upload');
    var published = false;
    try {
      return await use(c, (client) async {
        await _absent(client, parent, source.name);
        onProgress?.call(UploadProgress(UploadPhase.preparing, 0, source.size));
        await client.write(
          temporary,
          source,
          (sent) => onProgress?.call(
            UploadProgress(UploadPhase.uploading, sent, source.size),
          ),
        );
        final saved = await _stat(client, root, temporary);
        require(saved.size == source.size, '上传文件大小校验失败');
        RequestScope.checkpoint();
        await _absent(client, parent, source.name);
        WriteRequestScope.current?.markSent();
        await client.rename(temporary, id);
        published = true;
        await WriteRequestScope.current?.acceptedId(id);
        onProgress?.call(
          UploadProgress(UploadPhase.finishing, source.size, source.size),
        );
        return CloudFile(
          id: id,
          name: source.name,
          parentId: parent,
          size: source.size,
          modifiedAt: saved.modifiedAt,
        );
      });
    } finally {
      if (!published) await _removeTemporary(c, temporary);
    }
  }

  Future<void> _removeTemporary(Credential c, String id) async {
    // Cancellation closes the transfer socket. Use a fresh bounded request to
    // remove only our unique staging file, preserving the account guard.
    final cleanup = RequestScope();
    final timer = Timer(const Duration(seconds: 8), cleanup.cancel);
    try {
      await cleanup.run(
        () => use(c, (client) => client.delete(id, directory: false)),
      );
    } catch (_) {
      // Offline/expired accounts may leave a hidden .upload file on the server.
      // Never mask the transfer failure or delete a possibly published target.
    } finally {
      timer.cancel();
      cleanup.cancel();
    }
  }

  Future<void> _move(
    BrowseSession s,
    CloudFile file,
    String target,
    Credential c,
  ) async {
    final root = location(s, c);
    require(
      file.id != '/' &&
          target != file.id &&
          (!file.isDirectory || !target.startsWith('${file.id}/')),
      '不能移动根目录或移入自身',
    );
    await use(c, (client) async {
      await _absent(client, root.parent(target), root.parts(target).last);
      await client.rename(file.id, target);
    });
  }

  @override
  Future<void> rename(
    BrowseSession s,
    CloudFile f,
    String name,
    Credential c,
  ) => _move(s, f, location(s, c).child(f.parentId, name), c);
  @override
  Future<void> move(
    BrowseSession s,
    List<CloudFile> files,
    String target,
    Credential c,
  ) async {
    for (final file in files) {
      await _move(s, file, location(s, c).child(target, file.name), c);
    }
  }

  @override
  Future<void> delete(
    BrowseSession s,
    List<CloudFile> files,
    Credential c,
  ) async {
    location(s, c);
    await use(c, (client) async {
      var visited = 0;
      Future<void> remove(CloudFile file, int depth) async {
        RequestScope.checkpoint();
        require(
          file.id != '/' && depth < 64 && ++visited <= 10000,
          '删除目录层级或数量超过限制',
        );
        if (file.isDirectory) {
          for (final child in await client.list(file.id)) {
            await remove(child, depth + 1);
          }
        }
        await client.delete(file.id, directory: file.isDirectory);
      }

      for (final file in files) {
        await remove(file, 0);
      }
    });
  }

  Future<void> close() async {
    _closed = true;
    for (final client in _active.keys.toList()) {
      client.abort();
    }
    _passwords.clear();
    _connecting.clear();
    await _relay.close();
  }
}
