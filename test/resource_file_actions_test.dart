import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/app_services.dart';
import 'package:asterlink/core/json.dart';
import 'package:asterlink/data/http.dart';
import 'package:asterlink/data/resource_file_actions.dart';
import 'package:asterlink/data/resource_pool_preview.dart';
import 'package:asterlink/data/resource_search.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/domain/downloads.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/domain/resource_search.dart';
import 'package:asterlink/ui/browser_page.dart';
import 'cloud_accounts_favorites_test.dart' show addFixtureAccount;
import 'resource_search_test.dart' show SearchApiFixture;
import 'support.dart';

const first = CloudFile(
  id: 'first',
  name: 'first.txt',
  size: 123,
  parentId: 'root',
);
const second = CloudFile(
  id: 'second',
  name: 'second.txt',
  size: 123,
  parentId: 'root',
);
const folder = CloudFile(
  id: 'folder',
  name: 'Folder',
  isDirectory: true,
  parentId: 'root',
);

class _Connector extends CloudConnector {
  @override
  CloudPlatform get platform => CloudPlatform.quark;
  final opened = <String>[];
  final downloads = <(String, String)>[];
  final saves = <(String, List<String>, String, String)>[];
  String? failSave;
  bool failDownload = false;
  bool privateParent = false;
  @override
  Future<CloudAccount> account(Credential credential) async =>
      const CloudAccount('test');
  @override
  Future<BrowseSession> openPersonal(Credential credential) async =>
      const BrowseSession(
        platform: CloudPlatform.quark,
        mode: BrowseMode.personal,
        title: 'My drive',
        rootId: 'personal',
      );
  @override
  Future<BrowseSession> openShare(
    ParsedLink link,
    Credential? credential,
  ) async {
    opened.add(link.shareId!);
    return BrowseSession(
      platform: CloudPlatform.quark,
      mode: BrowseMode.share,
      title: 'Search share',
      rootId: link.shareId == 'original' ? 'root' : 'pool-root',
    );
  }

  @override
  Future<List<CloudFile>> list(
    BrowseSession session,
    String parentId,
    Credential? credential,
  ) async {
    if (parentId == 'personal') return [];
    if (parentId == 'folder') {
      return [
        const CloudFile(
          id: 'child',
          name: 'child.txt',
          size: 123,
          parentId: 'folder',
        ),
      ];
    }
    if (parentId == 'pool-root') {
      return [
        const CloudFile(
          id: 'new-first',
          name: 'first.txt',
          size: 123,
          parentId: 'pool-root',
        ),
      ];
    }
    return [
      if (privateParent)
        CloudFile.fromJson({
          ...first.toJson(),
          'parentId': 'private-owner-folder',
        })
      else
        first,
      second,
      folder,
    ];
  }

  @override
  Future<DownloadSpec> download(
    BrowseSession session,
    CloudFile file,
    Credential? credential,
  ) async {
    downloads.add((session.sourceLink!.shareId!, file.id));
    if (failDownload) throw const AppException('test download stopped');
    return DownloadSpec(
      url: 'https://download.example.test/${file.id}',
      fileName: file.name,
      expectedSize: file.size,
    );
  }

  @override
  Future<void> saveShare(
    BrowseSession session,
    List<CloudFile> files,
    String target,
    Credential credential,
  ) async {
    if (session.sourceLink?.shareId == failSave) {
      throw const AppException('test save stopped');
    }
    saves.add((
      session.sourceLink!.shareId!,
      files.map((file) => file.id).toList(),
      target,
      credential.label,
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppServices services;
  late Directory directory;
  late _Connector connector;
  late SearchApiFixture api;
  late ResourcePoolPreview pool;
  late BrowseSession original;
  var used = false;

  setUp(() async {
    used = false;
    directory = Directory.systemTemp.createTempSync('search-file-actions-');
    api = SearchApiFixture((_, _) => const Stream.empty());
    final store = StateStore.memory({
      'settings': {'browserView': 'list', 'theme': 'Light'},
      'credentials': {
        CloudPlatform.quark.key: Credential('Selected account', {
          'cookie': 'fixture',
        }, updatedAt: 1).toJson(),
      },
    });
    services = AppServices(
      store: store,
      resourceSearch: ResourceSearch(store: store, api: api),
      dataDirectory: directory,
      cacheDirectory: Directory('${directory.path}/cache'),
      transport: FakeNative(),
      files: FakeFiles(Directory('${directory.path}/downloads')),
      http: FakeHttp(),
      platformFeatures: false,
      controlEnabled: false,
    );
    connector = _Connector();
    services.cloud.connectors[CloudPlatform.quark] = connector;
    await services.initialize();
    api.resolve = (hit, _, selection) async {
      if (used) {
        return ResourceSearchOpenResult(
          hit: hit,
          mode: 'original',
          reason: 'policy_probability',
          policyReason: 'daily_limit',
        );
      }
      used = true;
      return ResourceSearchOpenResult.fromJson(hit, {
        'mode': 'temp_share',
        'url': 'https://pan.quark.cn/s/converted',
        'transfer_scope': 'file',
        'source_file_id': selection.fileId,
      });
    };
    pool = ResourcePoolPreview(
      source: ResourceSearchHit.fromRaw({
        'url': 'https://pan.quark.cn/s/original',
        'title': 'Search result',
      }),
      api: api,
      cloud: services.cloud,
    );
    original = await services.cloud.share(pool.source.link!);
  });
  tearDown(() async {
    await services.close();
    directory.deleteSync(recursive: true);
  });
  void browserTest(String name, WidgetTesterCallback body) {
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        // Queue shutdown waits for already scheduled fake-clock callbacks as
        // well as real filesystem work. Advance both before leaving the test.
        var closed = false;
        final closing = services.close().whenComplete(() => closed = true);
        for (var i = 0; i < 100 && !closed; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(closed, isTrue, reason: 'download queue must finish shutdown');
        await closing;
      }
    });
  }

  Future<DownloadSpec> refresh(DownloadSpec spec) => RequestScope().run(
    () => ResourceFileActions.refreshDownload(
      spec,
      cloud: services.cloud,
      api: api,
    ),
  );
  Future<void> save(
    List<CloudFile> files, {
    void Function(List<CloudFile>)? completed,
  }) => RequestScope().run(
    () => ResourceFileActions.save(
      pool,
      original,
      files,
      'chosen-folder',
      parentId: (_) => 'root',
      onSaved: completed ?? (_) {},
    ),
  );

  test(
    'queued downloads resolve lazily, retain original origin and use original on retry after daily success',
    () async {
      final queued = ResourceFileActions.planDownload(
        pool,
        original,
        first,
        parentId: 'root',
      );
      expect(api.openCalls, isEmpty);
      final restored = DownloadSpec.fromJson(queued.toJson());
      connector.privateParent = true;
      final ready = await refresh(restored);
      expect(connector.downloads, [('converted', 'new-first')]);
      expect(api.openSelections.single.parentId, 'root');
      expect(
        DownloadOrigin.fromJson(ready.source!).session.sourceLink!.shareId,
        'original',
      );
      expect(ResourceFileActions.owns(ready), isTrue);
      await refresh(DownloadSpec.fromJson(ready.toJson()));
      expect(connector.downloads.last, ('original', 'first'));
      expect(connector.opened.where((id) => id == 'converted'), hasLength(1));
    },
  );

  test(
    'save and preview share the same allowance and save targets the selected account and directory',
    () async {
      await save([first]);
      expect(connector.saves.single.$1, 'converted');
      expect(connector.saves.single.$2, ['new-first']);
      expect(connector.saves.single.$3, 'chosen-folder');
      expect(connector.saves.single.$4, 'Selected account');
      final preview = await pool.resolve(original, second, [], RequestScope());
      expect(preview.session, same(original));
      await refresh(
        ResourceFileActions.planDownload(
          pool,
          original,
          second,
          parentId: 'root',
        ),
      );
      expect(connector.downloads.single, ('original', 'second'));
    },
  );

  test(
    'folders bypass the backend and retain folder IDs in mixed saves',
    () async {
      await save([folder]);
      expect(api.openCalls, isEmpty);
      expect(connector.saves.single.$2, ['folder']);
      await save([folder, first, second]);
      expect(api.openSelections.map((s) => s.fileId), ['first', 'second']);
      expect(connector.saves[1].$2, ['folder', 'second']);
      expect(connector.saves[2].$2, ['new-first']);
    },
  );

  test(
    'search saves use the chosen account for both converted and original files',
    () async {
      final vault = services.vault;
      final previous = original.accountId;
      final id = await addFixtureAccount(
        vault,
        CloudPlatform.quark,
        'Destination account',
        2,
      );
      final destination = await services.cloud.personal(
        CloudPlatform.quark,
        accountId: id,
      );

      await RequestScope().run(
        () => ResourceFileActions.save(
          pool,
          original,
          [first, second],
          'chosen-folder',
          destination: destination,
          parentId: (_) => 'root',
          onSaved: (_) {},
        ),
      );

      expect(
        connector.saves.map((call) => [call.$1, call.$2, call.$3, call.$4]),
        [
          [
            'original',
            ['second'],
            'chosen-folder',
            'Destination account',
          ],
          [
            'converted',
            ['new-first'],
            'chosen-folder',
            'Destination account',
          ],
        ],
      );
      expect(vault.activeAccountId(CloudPlatform.quark), previous);
    },
  );

  test(
    'recommendation resources do not attach a download policy or request a save conversion',
    () async {
      pool = ResourcePoolPreview(
        source: ResourceSearchHit.fromRaw({
          'url': pool.source.url,
          'recommendation_id': 7,
        }),
        api: api,
        cloud: services.cloud,
      );
      expect(
        ResourceFileActions.owns(
          ResourceFileActions.planDownload(
            pool,
            original,
            first,
            parentId: 'root',
          ),
        ),
        isFalse,
      );
      await save([first]);
      expect(api.openCalls, isEmpty);
      expect(connector.saves.single.$1, 'original');
    },
  );

  test(
    'failed or cancelled conversion never writes to the personal destination',
    () async {
      api.resolve = (_, _, _) =>
          Future.error(const AppException('conversion failed'));
      await expectLater(save([folder, first]), throwsA(isA<AppException>()));
      expect(connector.saves, isEmpty);
      final waiting = Completer<ResourceSearchOpenResult>();
      api.resolve = (_, _, _) => waiting.future;
      final scope = RequestScope();
      final pending = expectLater(
        scope.run(
          () => ResourceFileActions.save(
            pool,
            original,
            [first],
            'chosen-folder',
            parentId: (_) => 'root',
            onSaved: (_) {},
          ),
        ),
        throwsA(isA<AppException>()),
      );
      await Future<void>.delayed(Duration.zero);
      scope.cancel();
      await pending;
      expect(api.openCancellations.last.isCancelled, isTrue);
      waiting.complete(
        ResourceSearchOpenResult(
          hit: pool.source,
          mode: 'original',
          reason: 'policy_probability',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(connector.saves, isEmpty);
    },
  );

  test(
    'partial personal saves report only confirmed files for selective retry',
    () async {
      connector.failSave = 'converted';
      final saved = <String>[];
      await expectLater(
        save([
          first,
          second,
        ], completed: (files) => saved.addAll(files.map((f) => f.id))),
        throwsA(isA<AppException>()),
      );
      expect(saved, ['second']);
      expect(connector.saves.single.$2, ['second']);
      await save([first]);
      expect(connector.saves.last.$2, ['first']);
    },
  );

  test(
    'large selection stops requesting once the backend reports the daily limit',
    () async {
      await save([
        first,
        second,
        for (var i = 0; i < 40; i++)
          CloudFile(id: 'extra-$i', name: 'extra-$i.txt', size: 123),
      ]);
      expect(api.openCalls, hasLength(2));
      expect(connector.saves.first.$2, hasLength(41));
      expect(connector.saves.last.$2, ['new-first']);
    },
  );

  test(
    'old download records remain ordinary and unknown account revisions stop before conversion',
    () async {
      final ordinary = services.cloud.planDownload(original, first);
      expect(
        ResourceFileActions.owns(DownloadSpec.fromJson(ordinary.toJson())),
        isFalse,
      );
      final queued = ResourceFileActions.planDownload(
        pool,
        original,
        first,
        parentId: 'root',
      );
      final invalid = queued.copyWith(
        source: {...queued.source!, 'accountRevision': 999},
      );
      await expectLater(refresh(invalid), throwsA(isA<AppException>()));
      expect(api.openCalls, isEmpty);
      expect(connector.downloads, isEmpty);
    },
  );

  test(
    'a legacy backend without policy_reason keeps the ordinary response contract',
    () async {
      api.resolve = (hit, _, _) async => ResourceSearchOpenResult.fromJson(
        hit,
        {'mode': 'original', 'reason': 'policy_disabled'},
      );
      await save([first, second]);
      expect(connector.saves.single.$1, 'original');
      expect(connector.saves.single.$2, ['first', 'second']);
    },
  );

  browserTest(
    'direct download queues only selected files for backend resolution; folders stay ordinary',
    (tester) async {
      connector.failDownload = true;
      // AppServices deliberately owns the same API used by the search browser.
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserPage(
            services,
            original,
            poolPreview: pool,
            initialItems: const [first, folder],
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('first.txt操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载'));
      await tester.pump();
      for (var i = 0; i < 80 && connector.downloads.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(api.openCalls, hasLength(1));
      expect(connector.downloads.single, ('converted', 'new-first'));
      expect(
        ResourceFileActions.owns(services.downloads.tasks.single.spec),
        isTrue,
      );
      expect(services.downloads.tasks.single.spec.folderBatchId, isEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Folder操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载'));
      await tester.pump();
      for (var i = 0; i < 80 && connector.downloads.length < 2; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(api.openCalls, hasLength(1));
      final directoryTask = services.downloads.tasks.firstWhere(
        (task) => task.spec.fileName == 'child.txt',
      );
      expect(ResourceFileActions.owns(directoryTask.spec), isFalse);
      expect(directoryTask.spec.relativePath, 'Folder');
      expect(directoryTask.spec.folderBatchId, isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  browserTest(
    'direct save uses the converted file after destination confirmation',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: BrowserPage(
            services,
            original,
            poolPreview: pool,
            initialItems: const [first],
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('first.txt操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('转存到我的网盘'));
      await tester.tap(find.text('转存到我的网盘'));
      await tester.pumpAndSettle();
      expect(api.openCalls, isEmpty);
      await tester.tap(find.text('选择“全部文件”'));
      await tester.pumpAndSettle();
      expect(api.openCalls, hasLength(1));
      expect(connector.saves.single.$1, 'converted');
      expect(connector.saves.single.$2, ['new-first']);
      expect(connector.saves.single.$3, 'personal');
      expect(connector.saves.single.$4, 'Selected account');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
