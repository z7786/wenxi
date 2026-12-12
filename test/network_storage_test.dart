import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/core/json.dart';
import 'package:asterlink/data/http.dart';
import 'package:asterlink/data/providers/network_storage.dart';
import 'package:asterlink/data/providers/network_storage_client.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/domain/network_storage.dart';
import 'package:asterlink/domain/uploads.dart';
import 'package:asterlink/data/backup_targets.dart';
import 'package:asterlink/data/classified_backup.dart';
import 'package:asterlink/data/cleanup_outbox.dart';
import 'package:asterlink/data/cloud_repository.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/download/transfer_http.dart';
import 'package:asterlink/upload/upload_manager.dart';
import 'support.dart';

class MemoryNetworkFiles {
  final files = <String, List<int>>{};
  final directories = {'/'};
  final clients = <MemoryNetworkClient>[];
  bool failWrite = false;
  Completer<void>? hold;
  NetworkStorageClient create(
    NetworkStorageLocation root,
    Credential c,
    String password,
  ) {
    final client = MemoryNetworkClient(this, root);
    clients.add(client);
    return client;
  }
}

class MemoryNetworkClient implements NetworkStorageClient {
  MemoryNetworkClient(this.storage, this.root);
  final MemoryNetworkFiles storage;
  final NetworkStorageLocation root;
  bool closed = false;
  @override
  Future<void> connect() async {}
  @override
  void abort() {
    closed = true;
  }

  @override
  Future<void> close() async => abort();
  @override
  Future<List<CloudFile>> list(String parent) async => [
    for (final id in {...storage.directories, ...storage.files.keys})
      if (id != '/' && root.parent(id) == parent)
        CloudFile(
          id: id,
          name: root.parts(id).last,
          parentId: parent,
          isDirectory: storage.directories.contains(id),
          size: storage.files[id]?.length ?? 0,
          modifiedAt: '2026-11-29',
        ),
  ];
  @override
  Future<void> mkdir(String id) async {
    storage.directories.add(id);
  }

  @override
  Future<void> rename(String source, String target) async {
    if (storage.files.containsKey(source)) {
      storage.files[target] = storage.files.remove(source)!;
    } else {
      storage.directories.remove(source);
      storage.directories.add(target);
    }
  }

  @override
  Future<void> delete(String id, {required bool directory}) async {
    if (closed) throw StateError('connection closed');
    storage.files.remove(id);
    storage.directories.remove(id);
  }

  @override
  Future<void> read(
    String id,
    int start,
    int end,
    Future<void> Function(Stream<List<int>>) consume,
  ) => consume(Stream.value(storage.files[id]!.sublist(start, end)));
  @override
  Future<void> write(
    String id,
    UploadFile source,
    void Function(int) progress,
  ) async {
    final bytes = <int>[];
    storage.files[id] = bytes;
    await for (final chunk in source.openRead()) {
      bytes.addAll(chunk);
      progress(bytes.length);
      if (storage.failWrite) throw const AppException('模拟上传中断');
      if (storage.hold != null) {
        await RequestScope.cancellable(storage.hold!.future);
      }
    }
  }
}

UploadFile payload(String name, List<int> bytes) => UploadFile(
  name: name,
  size: bytes.length,
  read: (start, end) => Stream.value(bytes.sublist(start, end)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // These are protocol tests with a real loopback HTTP relay.
  HttpOverrides.global = null;
  for (final platform in [CloudPlatform.ftp, CloudPlatform.smb]) {
    final url = platform == CloudPlatform.ftp
        ? 'ftp://localhost:2121/资料/'
        : 'smb://localhost:1445/share/资料/';
    test(
      '${platform.key} validates roots and identities without exporting temporary password',
      () {
        final root = NetworkStorageLocation(url, platform);
        expect(
          root.remote(root.child('/', 'a #%;=.txt')),
          endsWith('/资料/a #%;=.txt'),
        );
        for (final invalid in ['../outside', 'a/b', 'a\\b', '\n']) {
          expect(() => root.child('/', invalid), throwsA(isA<AppException>()));
        }
        expect(
          () => NetworkStorageLocation(
            '${platform.name}://localhost/share/../escape',
            platform,
          ),
          throwsA(isA<AppException>()),
        );
        final c = root.credential(
          username: 'user',
          password: 'temporary-secret',
          domain: '',
          remember: false,
        );
        expect(jsonEncode(c.toJson()), isNot(contains('temporary-secret')));
        expect(
          c.field('userId'),
          isNot(
            root
                .credential(
                  username: 'other',
                  password: '',
                  domain: '',
                  remember: false,
                )
                .field('userId'),
          ),
        );
      },
    );
    test(
      '${platform.key} streams upload and ranged download, protects names and revokes local URLs',
      () async {
        final storage = MemoryNetworkFiles();
        final connector = NetworkStorageConnector(
          platform,
          factory: storage.create,
        );
        addTearDown(connector.close);
        final c = NetworkStorageLocation(url, platform).credential(
          username: 'user',
          password: 'secret',
          domain: '',
          remember: false,
        );
        await connector.connect(c, 'secret');
        connector.finishConnection(c, saved: true);
        final session = await connector.openPersonal(c);
        final bytes = List.generate(200000, (i) => i % 251);
        final folder = await connector.createFolder(session, '/', '电影', c);
        final saved = await connector.upload(
          session,
          folder.id,
          payload('片源.mkv', bytes),
          c,
        );
        expect(storage.files[saved.id], bytes);
        expect(
          storage.files.keys.where((id) => id.endsWith('.upload')),
          isEmpty,
        );
        await expectLater(
          connector.upload(session, folder.id, payload('片源.mkv', [9]), c),
          throwsA(isA<AppException>()),
        );
        final spec = await connector.download(session, saved, c);
        expect(jsonEncode(spec.toJson()), isNot(contains('secret')));
        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final request = await client.getUrl(Uri.parse(spec.url));
        request.headers.set('range', 'bytes=65530-130000');
        final response = await request.close();
        expect(response.statusCode, 206);
        expect(
          await response.fold<List<int>>([], (a, b) => a..addAll(b)),
          bytes.sublist(65530, 130001),
        );
        connector.retainSessions([]);
        expect(
          (await (await client.getUrl(Uri.parse(spec.url))).close()).statusCode,
          404,
        );
        expect(storage.clients.every((c) => c.closed), isTrue);
      },
    );
    test(
      '${platform.key} backup queue publishes, reads back and restores a classified snapshot',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'network-backup-',
        );
        final storage = MemoryNetworkFiles();
        final connector = NetworkStorageConnector(
          platform,
          factory: storage.create,
        );
        final store = StateStore.memory(), vault = Vault(store);
        final credential = NetworkStorageLocation(url, platform).credential(
          username: 'test-user',
          password: 'fixture-secret',
          domain: '',
          remember: true,
        );
        await vault.putCredential(platform, credential);
        final cleanups = CleanupOutbox(store, FakeHttp());
        final cloud = CloudRepository(FakeHttp(), vault, cleanups);
        cloud.connectors[platform] = connector;
        final uploads = UploadManager(store: store, cloud: cloud),
            http = TransferHttp();
        addTearDown(() async {
          await uploads.close();
          uploads.dispose();
          http.dio.close(force: true);
          await connector.close();
          await directory.delete(recursive: true);
        });
        final target = CloudBackupTarget(
          cloud: cloud,
          uploads: uploads,
          http: http,
          cleanups: cleanups,
          directory: directory,
          session: await cloud.personal(platform),
          parent: '/',
        );
        final transfers = BackupTransfers(store, directory);
        final bytes = await ClassifiedBackupRepository(
          store,
        ).create(categories: {BackupCategory.accounts});
        final job = await transfers.stage(bytes, {'kind': 'cloud'});
        await transfers.send(job, target);
        final versions = await transfers.versions(target);
        expect(versions, hasLength(1));
        final restored = await transfers.download(target, versions.single);
        expect(restored, bytes);
        final destination = StateStore.memory();
        final backup = ClassifiedBackupRepository(destination);
        final preview = await backup.preview(restored, '');
        await backup.restore(preview, categories: {BackupCategory.accounts});
        expect(
          Vault(destination).credential(platform)?.primary,
          credential.primary,
        );
        expect(storage.files.length, 2);
        expect(storage.files.keys.any((k) => k.endsWith('.upload')), isFalse);
      },
    );
    test(
      '${platform.key} failure and cancellation never publish partial target',
      () async {
        final storage = MemoryNetworkFiles();
        final connector = NetworkStorageConnector(
          platform,
          factory: storage.create,
        );
        addTearDown(connector.close);
        final c = NetworkStorageLocation(
          url,
          platform,
        ).credential(username: '', password: '', domain: '', remember: true);
        final s = await connector.openPersonal(c);
        storage.failWrite = true;
        await expectLater(
          connector.upload(s, '/', payload('failed.bin', [1, 2]), c),
          throwsA(isA<AppException>()),
        );
        expect(storage.files, isEmpty);
        storage.failWrite = false;
        storage.hold = Completer<void>();
        final scope = RequestScope();
        final operation = scope.run(
          () => connector.upload(s, '/', payload('cancel.bin', [1, 2]), c),
        );
        final expectation = expectLater(
          operation,
          throwsA(isA<AppException>()),
        );
        while (storage.files.isEmpty) {
          await Future<void>.delayed(const Duration(milliseconds: 1));
        }
        scope.cancel();
        await expectation;
        await Future<void>.delayed(Duration.zero);
        expect(storage.files, isEmpty);
        expect(storage.clients.every((c) => c.closed), isTrue);
      },
    );
  }
}
