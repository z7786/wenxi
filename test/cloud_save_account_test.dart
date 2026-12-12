import 'dart:async';
import 'package:asterlink/core/json.dart';
import 'package:asterlink/data/cleanup_outbox.dart';
import 'package:asterlink/data/cloud_repository.dart';
import 'package:asterlink/data/http.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/domain/public_share_route.dart';
import 'package:flutter_test/flutter_test.dart';
import 'cloud_accounts_favorites_test.dart' show addFixtureAccount;
import 'support.dart';

class _AccountSaveConnector extends CloudConnector {
  _AccountSaveConnector(this.platform, this.vault);
  @override
  final CloudPlatform platform;
  final Vault vault;
  final opened = <String>[];
  final saves = <(String, String, String, String)>[];
  Completer<void>? pending;
  bool changedFile = false;

  @override
  Future<BrowseSession> openShare(ParsedLink link, Credential? c) async {
    opened.add(c!.label);
    await pending?.future;
    return BrowseSession(
      platform: platform,
      mode: BrowseMode.share,
      title: '分享',
      rootId: 'fresh-root',
      metadata: {'share-token': 'fresh-${c.label}'},
    );
  }

  @override
  Future<List<CloudFile>> list(
    BrowseSession session,
    String parent,
    Credential? c,
  ) async {
    expect(vault.credential(platform)?.label, c!.label);
    expect(parent, 'fresh-root');
    return [
      CloudFile(
        id: 'file',
        name: '资料.txt',
        size: changedFile ? 2 : 1,
        token: 'file-${c.label}',
      ),
    ];
  }

  @override
  Future<void> saveShare(
    BrowseSession session,
    List<CloudFile> files,
    String target,
    Credential c,
  ) async {
    expect(vault.credential(platform)?.label, c.label);
    expect(session.accountId, vault.accountId(platform));
    saves.add((
      c.label,
      session.meta('share-token'),
      files.single.token,
      target,
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in [CloudPlatform.quark, CloudPlatform.baidu]) {
    test(
      'Share save uses the chosen $platform account and refreshed tokens',
      () async {
        final store = StateStore.memory();
        addTearDown(store.dispose);
        final vault = Vault(store), http = FakeHttp();
        final repo = CloudRepository(http, vault, CleanupOutbox(store, http));
        final connector = _AccountSaveConnector(platform, vault);
        repo.connectors[platform] = connector;
        final first = await addFixtureAccount(vault, platform, 'first', 1);
        final second = await addFixtureAccount(vault, platform, 'second', 2);
        await vault.activate(platform, first);
        final share = BrowseSession(
          platform: platform,
          mode: BrowseMode.share,
          title: '分享',
          rootId: 'old-root',
          sourceLink: ParsedLink(
            source: 'fixture',
            url: 'https://example.test/s/file',
            kind: LinkKind.cloudShare,
            platform: platform,
            shareId: 'share',
          ),
          metadata: {'share-token': 'old-first'},
        ).withAccount(first);
        const file = CloudFile(
          id: 'file',
          name: '资料.txt',
          parentId: 'old-root',
          size: 1,
          token: 'old-file',
        );
        final target = BrowseSession(
          platform: platform,
          mode: BrowseMode.personal,
          title: '目标',
          rootId: 'root',
        ).withAccount(second);

        await repo.saveShare(share, [file], 'folder', destination: target);
        expect(connector.opened, ['second']);
        expect(connector.saves, [
          ('second', 'fresh-second', 'file-second', 'folder'),
        ]);
        expect(vault.activeAccountId(platform), first);

        // A removed target must fail instead of selecting the active first account.
        await vault.removeAccount(platform, second);
        await expectLater(
          repo.saveShare(share, [file], 'folder', destination: target),
          throwsA(isA<AppException>()),
        );
        expect(connector.saves, hasLength(1));
      },
    );
  }

  for (final failure in ['cancel', 'credential', 'file']) {
    test('Failed destination preparation ($failure) submits no save', () async {
      final store = StateStore.memory();
      addTearDown(store.dispose);
      final vault = Vault(store), http = FakeHttp();
      final repo = CloudRepository(http, vault, CleanupOutbox(store, http));
      final connector = _AccountSaveConnector(CloudPlatform.quark, vault);
      repo.connectors[CloudPlatform.quark] = connector;
      final first = await addFixtureAccount(
        vault,
        CloudPlatform.quark,
        'first',
        1,
      );
      final second = await addFixtureAccount(
        vault,
        CloudPlatform.quark,
        'second',
        2,
      );
      final share = BrowseSession(
        platform: CloudPlatform.quark,
        mode: BrowseMode.share,
        title: '分享',
        rootId: 'old-root',
        sourceLink: ParsedLink(
          source: 'fixture',
          url: 'https://example.test/s/file',
          kind: LinkKind.cloudShare,
          platform: CloudPlatform.quark,
          shareId: 'share',
        ),
        metadata: {PublicShareRoute.metadataKey: 'remote'},
      ).withAccount(first);
      final target = BrowseSession(
        platform: CloudPlatform.quark,
        mode: BrowseMode.personal,
        title: '目标',
        rootId: 'root',
      ).withAccount(second);
      const file = CloudFile(
        id: 'file',
        name: '资料.txt',
        parentId: 'old-root',
        size: 1,
      );
      connector.pending = Completer<void>();
      connector.changedFile = failure == 'file';
      final scope = RequestScope();
      final save = scope.run(
        () => repo.saveShare(share, [file], 'folder', destination: target),
      );
      final expectation = expectLater(save, throwsA(isA<AppException>()));
      await until(() => connector.opened.isNotEmpty);
      if (failure == 'cancel') scope.cancel();
      if (failure == 'credential') {
        await vault.withAccount(
          CloudPlatform.quark,
          second,
          () => vault.putCredential(
            CloudPlatform.quark,
            Credential('second', {'primary': 'new'}, updatedAt: 3),
          ),
        );
      }
      connector.pending!.complete();
      await expectation;
      expect(connector.saves, isEmpty);
    });
  }
}
