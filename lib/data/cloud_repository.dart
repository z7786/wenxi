import 'dart:async';
import '../core/json.dart';
import '../core/operation_progress.dart';
import '../diagnostics/app_log.dart';
import '../download/download_request.dart';
import '../domain/models.dart';
import '../domain/baidu_share_route.dart';
import '../domain/public_share_route.dart';
import '../domain/quark_share_transfer.dart';
import '../platform/quark_transfer_device.dart';
import '../platform/file_access.dart' show safeFileName;
import '../domain/uploads.dart';
import '../domain/rapid_transfer.dart';
import '../domain/auth.dart';
import '../domain/ctfile_captcha.dart';
import '../domain/downloads.dart';
import '../domain/uc_video_download.dart';
import '../domain/download_retries.dart';
import '../domain/github_acceleration.dart';
import 'state_store.dart';
import 'http.dart';
import 'http_retry.dart';
import 'uploads/upload_concurrency.dart';
import 'cloud_browser_ua.dart';
import 'cleanup_outbox.dart';
import 'providers/baidu.dart';
import 'providers/baidu_public_parser.dart';
import 'providers/baidu_public_password.dart';
import 'parser_rules/hub.dart';
import 'providers/ctfile.dart';
import 'providers/feijipan.dart';
import 'providers/pikpak.dart';
import 'providers/github.dart';
import 'providers/webdav.dart';
import 'providers/network_storage.dart';
import 'providers/quark.dart';
import 'providers/uc.dart';
import 'providers/pan123.dart';
import 'providers/c139.dart';
import 'providers/tianyi.dart';
import 'providers/tianyi_login.dart';
import 'providers/lanzou.dart';
import 'providers/guangya.dart';
import 'providers/aliyun.dart';
import 'providers/ilanzou.dart';
import 'providers/weiyun.dart';
import 'providers/wopan.dart';
import 'providers/pan115.dart';
import 'providers/xunlei.dart';
import 'providers/xunlei_protocol.dart';
import 'providers/xunlei_login.dart';
import 'cloud_command_resolver.dart';

class _CloudWriteTarget {
  final gate = UploadWorkLimiter(1, reentrant: true);
  int users = 0;
}

class CloudRepository {
  CloudRepository(
    JsonHttp transport,
    this.vault,
    this.cleanups, {
    this.checkAccess,
    this.preparationRetries,
    this.retryWait,
    this.directShareDownloadEnabled,
    bool Function()? quarkFastDownloadEnabled,
    QuarkTransferDevice? quarkTransferDevice,
    GitHubAcceleration Function()? githubAcceleration,
    ParserRuleHub? parserHub,
    DateTime Function()? clock,
  }) : http = transport is RetryingJsonHttp
           ? transport
           : RetryingJsonHttp(transport) {
    browserUa = CloudBrowserUa(vault);
    JsonHttp browser(CloudPlatform platform) => browserHttp(platform);
    final devices = XunleiDevices(vault);
    publicPasswords = BaiduPublicPasswords(
      http,
      store: vault,
      clock: clock,
      cleanups: cleanups,
    );
    publicParser = BaiduPublicParser(
      http,
      passwords: publicPasswords,
      hub: parserHub,
    );
    connectors = {
      CloudPlatform.webdav: WebDavConnector(),
      CloudPlatform.ftp: NetworkStorageConnector(CloudPlatform.ftp),
      CloudPlatform.smb: NetworkStorageConnector(CloudPlatform.smb),
      CloudPlatform.github: GitHubConnector(
        http,
        acceleration: githubAcceleration,
      ),
      CloudPlatform.pikpak: PikPakConnector(
        browser(CloudPlatform.pikpak),
        vault,
        stageCleanup: _stageCleanup,
      ),
      CloudPlatform.feijipan: FeijipanConnector(http, vault),
      CloudPlatform.ctfile: CtfileConnector(browser(CloudPlatform.ctfile)),
      CloudPlatform.baidu: BaiduConnector(
        http,
        store: vault,
        stageCleanup: _stageCleanup,
        publicParser: publicParser,
      ),
      CloudPlatform.quark: QuarkConnector(
        http,
        transferDevice: quarkTransferDevice,
        fastDownloadEnabled: quarkFastDownloadEnabled,
        store: vault,
        stageCleanup: _stageCleanup,
        directShareDownloadEnabled: directShareDownloadEnabled == null
            ? null
            : (authenticated) => directShareDownloadEnabled!(
                CloudPlatform.quark,
                authenticated,
              ),
      ),
      CloudPlatform.uc: UcConnector(
        browser(CloudPlatform.uc),
        store: vault,
        stageCleanup: _stageCleanup,
        directShareDownloadEnabled: directShareDownloadEnabled == null
            ? null
            : (authenticated) =>
                  directShareDownloadEnabled!(CloudPlatform.uc, authenticated),
      ),
      CloudPlatform.pan123: Pan123Connector(
        browser(CloudPlatform.pan123),
        vault,
        stageCleanup: _stageCleanup,
      ),
      CloudPlatform.xunlei: XunleiConnector(
        browser(CloudPlatform.xunlei),
        vault,
        devices,
        stageCleanup: _stageCleanup,
        passwordLogin: (username, password) =>
            xunleiLogin.password(username, password, rememberPassword: true),
      ),
      CloudPlatform.c139: C139Connector(
        browser(CloudPlatform.c139),
        stageCleanup: _stageCleanup,
      ),
      CloudPlatform.tianyi: TianyiConnector(
        browser(CloudPlatform.tianyi),
        store: vault,
        passwordLogin: (username, password) =>
            tianyiLogin.password(username, password),
      ),
      CloudPlatform.lanzou: LanzouConnector(browser(CloudPlatform.lanzou)),
      CloudPlatform.guangya: GuangyaConnector(
        browser(CloudPlatform.guangya),
        vault,
        stageCleanup: _stageCleanup,
      ),
      CloudPlatform.ilanzou: ILanzouConnector(
        browser(CloudPlatform.ilanzou),
        vault,
      ),
      CloudPlatform.weiyun: WeiyunConnector(
        browser(CloudPlatform.weiyun),
        vault,
      ),
      CloudPlatform.wopan: WopanConnector(browser(CloudPlatform.wopan), vault),
      CloudPlatform.pan115: Pan115Connector(browser(CloudPlatform.pan115)),
      CloudPlatform.aliyun: AliyunConnector(
        browser(CloudPlatform.aliyun),
        vault,
        stageCleanup: _stageCleanup,
      ),
    };
    xunleiLogin = XunleiLoginService(browser(CloudPlatform.xunlei), devices);
    tianyiLogin = TianyiLoginService(
      browser(CloudPlatform.tianyi),
      connectors[CloudPlatform.tianyi] as TianyiConnector,
    );
    cleanups.executeAction = (action) async {
      final platform = CloudPlatform.fromKey(action.str('platform'));
      require(
        {
              CloudPlatform.pan123,
              CloudPlatform.c139,
              CloudPlatform.tianyi,
              CloudPlatform.xunlei,
              CloudPlatform.aliyun,
              CloudPlatform.guangya,
              CloudPlatform.pikpak,
            }.contains(platform) &&
            action.str('kind') == 'temporary-folder',
        '无法识别云端清理任务',
      );
      final owner = _ownerForRevision(
        platform!,
        action.integer('accountRevision'),
        action['accountId']?.toString(),
      );
      await _withAccount(platform, owner, () async {
        final account = credential(platform);
        require(
          account.updatedAt == action.integer('accountRevision'),
          '账号已变化，原账号的临时文件清理暂缓',
        );
        final spaceId = action.str('driveId');
        final session = platform.supportsPersonalSpaces && spaceId.isNotEmpty
            ? await connector(
                platform,
              ).openPersonalSpace(CloudSpace(spaceId, ''), account)
            : await connector(platform).openPersonal(account);
        require(
          vault.credential(platform)?.updatedAt == account.updatedAt,
          '账号已变化，临时文件清理暂缓',
        );
        final id = action.str('folderId');
        require(
          id.isNotEmpty &&
              id != session.rootId &&
              RegExp(
                r'^AsterLink临时转存_[0-9a-f-]{36}$',
              ).hasMatch(action.str('name')),
          '临时目录标识无效',
        );

        // A delete request can reach the provider while its response is lost.
        // Treat a subsequent not-found result as success, but keep failures
        // for folders that still exist so a renamed or moved folder is never
        // silently discarded.
        Future<void> deleteOrAcceptMissing(
          Future<void> Function() action,
        ) async {
          try {
            await action();
          } catch (error, stack) {
            try {
              final current = (await connector(platform).list(
                session,
                session.rootId,
                account,
              )).where((file) => file.id == id).firstOrNull;
              if (current == null) return;
            } catch (_) {
              // Preserve the original deletion failure when verification is
              // unavailable due to a transient network or account error.
            }
            Error.throwWithStackTrace(error, stack);
          }
        }

        if (platform == CloudPlatform.xunlei) {
          // Renew credentials at cleanup time; a download may outlive its tokens.
          await deleteOrAcceptMissing(
            () => (connector(platform) as XunleiConnector)
                .deleteTemporaryFolder(id, credential(platform)),
          );
          return;
        }
        if (platform == CloudPlatform.pikpak) {
          await deleteOrAcceptMissing(
            () =>
                (connector(platform) as PikPakConnector).deleteTemporaryFolder(
                  id,
                  action.str('name'),
                  credential(platform),
                ),
          );
          return;
        }
        if (platform == CloudPlatform.aliyun) {
          await deleteOrAcceptMissing(
            () =>
                (connector(platform) as AliyunConnector).deleteTemporaryFolder(
                  session,
                  id,
                  action.str('name'),
                  credential(platform),
                ),
          );
          return;
        }
        if (platform == CloudPlatform.guangya) {
          await deleteOrAcceptMissing(
            () =>
                (connector(platform) as GuangyaConnector).deleteTemporaryFolder(
                  session,
                  id,
                  action.str('name'),
                  credential(platform),
                ),
          );
          return;
        }
        await deleteOrAcceptMissing(
          () => connector(platform).delete(session, [
            CloudFile(
              id: id,
              name: action.str('name'),
              isDirectory: true,
              parentId: session.rootId,
            ),
          ], account),
        );
      });
    };
  }
  final JsonHttp http;
  late final CloudBrowserUa browserUa;
  JsonHttp browserHttp(CloudPlatform platform) =>
      BrowserUaJsonHttp(http, browserUa, platform);
  final CredentialStore vault;
  final CleanupOutbox cleanups;
  late final BaiduPublicPasswords publicPasswords;
  late final BaiduPublicParser publicParser;
  final void Function(CloudPlatform)? checkAccess;
  final int Function()? preparationRetries;
  final Future<void> Function(Duration)? retryWait;
  final bool Function(CloudPlatform platform, bool authenticated)?
  directShareDownloadEnabled;
  final _preparationKey = Object();
  final _continuationKey = Object();
  final _readPreparationKey = Object();

  T _withAccount<T>(CloudPlatform p, String? id, T Function() action) {
    T scoped() => browserUa.run(p, action);
    return vault is Vault
        ? (vault as Vault).withAccount(p, id, scoped)
        : scoped();
  }

  String? _currentId(CloudPlatform p) =>
      vault is Vault ? (vault as Vault).accountId(p) : null;

  String? _ownerForRevision(CloudPlatform p, int? revision, String? id) {
    if (id != null) return id.isEmpty ? null : id;
    if (vault is! Vault || revision == null) return null;
    return (vault as Vault).accountForRevision(p, revision);
  }

  BrowseSession bindSession(BrowseSession session) {
    if (CloudBrowserUa.supports(session.platform)) {
      session = BrowseSession(
        platform: session.platform,
        mode: session.mode,
        title: session.title,
        rootId: session.rootId,
        sourceLink: session.sourceLink,
        metadata: {
          ...session.metadata,
          CloudBrowserUa.sessionField:
              session.meta(CloudBrowserUa.sessionField).isEmpty
              ? browserUa.selected(session.platform)
              : session.meta(CloudBrowserUa.sessionField),
        },
      );
    }
    return vault is Vault && session.accountId == null
        ? session.withAccount(_currentId(session.platform))
        : session;
  }

  T withSession<T>(BrowseSession session, T Function() action) {
    final id = session.accountId;
    return _withAccount(
      session.platform,
      id == null
          ? _currentId(session.platform)
          : id.isEmpty
          ? null
          : id,
      () => browserUa.run(
        session.platform,
        action,
        userAgent: session.meta(CloudBrowserUa.sessionField),
        locked: session.mode == BrowseMode.share,
      ),
    );
  }

  Credential? sessionCredential(BrowseSession session) =>
      withSession(session, () => vault.credential(session.platform));

  void ensureAvailable(CloudPlatform platform) {
    if (Zone.current[_continuationKey] != true) checkAccess?.call(platform);
  }

  // Only refreshes for already-owned tasks may bypass a maintenance switch.
  // Keeping this scope private prevents a new browse/parse from inheriting it.
  Future<T> _continue<T>(Future<T> Function() action) =>
      runZoned(action, zoneValues: {_continuationKey: true});
  Future<void> _stageCleanup(DownloadCleanup cleanup) async {
    final platform = CloudPlatform.fromKey(cleanup.action?.str('platform'));
    await cleanups.stage(
      cleanup,
      accountId: platform != null && vault is Vault
          ? _currentId(platform) ?? ''
          : null,
    );
    (Zone.current[_preparationKey] as List<DownloadCleanup>?)?.add(cleanup);
  }

  late final Map<CloudPlatform, CloudConnector> connectors;
  late final XunleiLoginService xunleiLogin;
  late final TianyiLoginService tianyiLogin;
  CloudConnector connector(CloudPlatform p) => connectors[p]!;
  Credential credential(CloudPlatform p) =>
      vault.credential(p) ?? (throw AccountLoginRequired('请先登录${p.label}'));

  final _writeTargets = <String, _CloudWriteTarget>{};

  /// One destination name across ordinary uploads, folder creation and cross-
  /// cloud writes. Different names keep running in parallel; a queued cancel
  /// cannot enter the provider, and nested writes reuse the existing lease.
  Future<T> withWriteTarget<T>(
    BrowseSession session,
    String parent,
    String name,
    Future<T> Function() action,
  ) => withSession(session, () {
    final key = encoded([
      session.platform.key,
      _currentId(session.platform),
      session.familyId,
      session.personalSpaceId,
      session.rootId,
      parent,
      name.toLowerCase(),
    ]);
    final target = _writeTargets.putIfAbsent(key, _CloudWriteTarget.new);
    target.users++;
    return target.gate.run(action).whenComplete(() {
      if (--target.users == 0) _writeTargets.remove(key);
    });
  });
  Future<BrowseSession> personal(
    CloudPlatform p, {
    String? accountId,
    String? spaceId,
  }) => _withAccount(p, accountId ?? _currentId(p), () async {
    ensureAvailable(p);
    require(p.requiresAccount, '支持不登录解析');
    final account = credential(p);
    require(spaceId == null || p.supportsPersonalSpaces, '该网盘不支持切换存储空间');
    final result = spaceId == null
        ? await connector(p).openPersonal(account)
        : await connector(
            p,
          ).openPersonalSpace(CloudSpace(spaceId, ''), account);
    _checkAccount(p, account);
    return bindSession(result);
  });

  Future<List<CloudSpace>> personalSpaces(
    CloudPlatform platform, {
    String? accountId,
  }) => _withAccount(platform, accountId ?? _currentId(platform), () async {
    ensureAvailable(platform);
    require(platform.supportsPersonalSpaces, '该网盘不支持切换存储空间');
    final account = credential(platform);
    final spaces = await connector(platform).personalSpaces(account);
    _checkAccount(platform, account);
    return spaces;
  });

  void _checkAccount(CloudPlatform platform, Credential account) {
    ensureAvailable(platform);
    RequestScope.checkpoint();
    require(
      vault.credential(platform)?.updatedAt == account.updatedAt,
      '账号已变化，请重新打开网盘',
    );
  }

  Future<List<CloudSpace>> familySpaces(CloudPlatform p, {String? accountId}) =>
      _withAccount(p, accountId ?? _currentId(p), () async {
        ensureAvailable(p);
        require(p.supportsFamilyCloud, '该网盘暂不支持家庭云');
        final account = credential(p);
        final spaces = await connector(p).familySpaces(account);
        _checkAccount(p, account);
        return spaces;
      });

  Future<BrowseSession> family(
    CloudPlatform p,
    String id, {
    String? accountId,
  }) => _withAccount(p, accountId ?? _currentId(p), () async {
    ensureAvailable(p);
    require(p.supportsFamilyCloud && id.isNotEmpty, '家庭云信息不完整');
    final account = credential(p), provider = connector(p);
    final spaces = await provider.familySpaces(account);
    _checkAccount(p, account);
    final space = spaces.where((s) => s.id == id).firstOrNull;
    require(space != null, '当前账号已无法访问该家庭云，请重新选择家庭');
    final session = await provider.openFamily(space!, account);
    _checkAccount(p, account);
    require(
      session.platform == p && session.isFamily && session.familyId == id,
      '家庭云来源不一致，请重新选择',
    );
    return bindSession(session);
  });

  Future<BrowseSession> reopenSpace(BrowseSession previous) => withSession(
    previous,
    () => previous.isFamily
        ? family(previous.platform, previous.familyId)
        : personal(
            previous.platform,
            spaceId: previous.personalSpaceId.isEmpty
                ? null
                : previous.personalSpaceId,
          ),
  );

  Future<BrowseSession> share(
    ParsedLink link, {
    bool preferQuarkMobileTransfer = false,
    BaiduShareRoute baiduRoute = BaiduShareRoute.account,
    String? parserSiteId,
    String? parserPasswordGrant,
    CtfileCaptchaProof? ctfileProof,
    String? ctfileAccessPass,
  }) async {
    final p = link.platform;
    require(p != null, '此链接不是支持的网盘分享');
    require(p!.supportsShareParsing, p.shareUnavailableMessage);
    return _withAccount(
      p,
      _currentId(p),
      () => browserUa.run(p, () async {
        ensureAvailable(p);
        final account = vault.credential(p);
        final provider = connector(p);
        final result = await OperationProgress.step(
          OperationStage.verifyShare,
          () => p != CloudPlatform.baidu && parserSiteId != null
              ? publicParser.openShare(
                  link,
                  parserSiteId: parserSiteId,
                  passwordGrant: parserPasswordGrant,
                )
              : provider is BaiduConnector
              ? provider.openShare(
                  link,
                  account,
                  route: baiduRoute,
                  parserSiteId: parserSiteId,
                  parserPasswordGrant: parserPasswordGrant,
                )
              : provider is CtfileConnector
              ? provider.openShare(
                  link,
                  account,
                  proof: ctfileProof,
                  accessPass: ctfileAccessPass,
                )
              : provider is LanzouConnector
              ? provider.openShare(link, account, incremental: true)
              : provider.openShare(link, account),
        );
        ensureAvailable(p);
        require(
          vault.credential(p)?.updatedAt == account?.updatedAt,
          '账号已变化，请重新解析分享',
        );
        return bindSession(
          preferQuarkMobileTransfer
              ? QuarkShareTransfer.preferMobile(result.withLink(link))
              : result.withLink(link),
        );
      }, fresh: vault.credential(p) == null),
    );
  }

  Future<ParsedLink> resolveCommand(CloudPlatform platform, String text) async {
    ensureAvailable(platform);
    final result = await CloudCommandResolver(http).resolve(platform, text);
    ensureAvailable(platform);
    return result;
  }

  Future<void> ensureParserPassword(BrowseSession session) async {
    if (!PublicShareRoute.uses(session)) return;
    final provider = connector(session.platform);
    if (session.platform == CloudPlatform.baidu) {
      if (provider is BaiduConnector) {
        await provider.ensurePublicPassword(session);
      }
    } else {
      await publicParser.ensurePassword(session);
    }
  }

  Future<List<CloudFile>> list(BrowseSession session, String parent) =>
      withSession(session, () async {
        final timer = Stopwatch()..start();
        ensureAvailable(session.platform);
        final account = session.mode == BrowseMode.personal
            ? credential(session.platform)
            : vault.credential(session.platform);
        final result = await OperationProgress.step(
          OperationStage.readFiles,
          () =>
              session.platform != CloudPlatform.baidu &&
                  PublicShareRoute.uses(session)
              ? publicParser.list(session, parent)
              : connector(session.platform).list(session, parent, account),
        );
        ensureAvailable(session.platform);
        require(
          vault.credential(session.platform)?.updatedAt == account?.updatedAt,
          '账号已变化，请重新打开文件列表',
        );
        DiagnosticLog.event(
          'browse.list_ready',
          fields: {
            'platform': session.platform.name,
            'count': result.length,
            'elapsedMs': timer.elapsedMilliseconds,
          },
        );
        return result;
      });

  Future<CloudFilePage> listPage(
    BrowseSession session,
    String parent, {
    String? cursor,
  }) => withSession(session, () async {
    ensureAvailable(session.platform);
    final account = session.mode == BrowseMode.personal
        ? credential(session.platform)
        : vault.credential(session.platform);
    final page = await OperationProgress.step(
      OperationStage.readFiles,
      () async {
        if (session.platform != CloudPlatform.baidu &&
            PublicShareRoute.uses(session)) {
          require(cursor == null, '文件列表分页已失效，请刷新');
          return CloudFilePage(await publicParser.list(session, parent));
        }
        return connector(
          session.platform,
        ).listPage(session, parent, account, cursor: cursor);
      },
    );
    ensureAvailable(session.platform);
    require(
      vault.credential(session.platform)?.updatedAt == account?.updatedAt,
      '账号已变化，请重新打开文件列表',
    );
    return page;
  });

  String directoryId(BrowseSession session, CloudFile file) =>
      session.platform == CloudPlatform.baidu
      ? file.token.ifEmpty(file.id)
      : file.id;

  Future<void> saveShare(
    BrowseSession session,
    List<CloudFile> files,
    String target, {
    BrowseSession? destination,
  }) => withSession(destination ?? session, () async {
    RequestScope.checkpoint();
    ensureAvailable(session.platform);
    if (destination != null) {
      require(
        destination.platform == session.platform &&
            destination.mode == BrowseMode.personal &&
            destination.accountId?.isNotEmpty == true,
        '转存目标账号信息缺失，请重新选择目录',
      );
    }
    final provider = connector(session.platform),
        account = credential(session.platform);
    final owner = _currentId(session.platform);
    final changedOwner = destination != null && session.accountId != owner;
    final ownedShare = session.withAccount(owner);
    if (!changedOwner &&
        (!PublicShareRoute.uses(session) ||
            session.platform == CloudPlatform.baidu)) {
      _checkAccount(session.platform, account);
      return provider.saveShare(ownedShare, files, target, account);
    }
    final link = session.sourceLink;
    require(link != null, '原分享信息缺失，请重新解析');
    final native = QuarkShareTransfer.inherit(
      session,
      await provider.openShare(link!, account),
    ).withLink(link).withAccount(owner);
    _checkAccount(session.platform, account);
    final parents = <String, Map<(String, bool), CloudFile>>{};
    final selected = <CloudFile>[];
    for (final file in files) {
      final parent = file.parentId.isEmpty || file.parentId == session.rootId
          ? native.rootId
          : file.parentId;
      var entries = parents[parent];
      if (entries == null) {
        final listed = await provider.list(native, parent, account);
        entries = <(String, bool), CloudFile>{};
        for (final entry in listed) {
          entries.putIfAbsent((entry.id, entry.isDirectory), () => entry);
        }
        parents[parent] = entries;
      }
      final fresh = entries[(file.id, file.isDirectory)];
      require(
        fresh != null && (file.size <= 0 || fresh.size == file.size),
        '分享文件已变化，请切换常规解析后再转存',
      );
      selected.add(fresh!);
    }
    RequestScope.checkpoint();
    _checkAccount(session.platform, account);
    await provider.saveShare(native, selected, target, account);
  });

  Future<CloudFile> createFolder(
    BrowseSession session,
    String parent,
    String name,
  ) => _writeFile(session, parent, name, (provider, account) {
    require(provider.canCreateFolderIn(session, parent), '当前目录不支持创建文件夹');
    return provider.createFolder(session, parent, name, account);
  });

  Future<String?> transferMd5(BrowseSession session, CloudFile file) =>
      withSession(session, () async {
        final owner = sessionCredential(session);
        return RequestScope.guarded(
          () => connector(session.platform).transferMd5(session, file, owner),
          () {
            ensureAvailable(session.platform);
            require(
              sessionCredential(session)?.updatedAt == owner?.updatedAt,
              '来源账号已变化，请重新打开文件列表',
            );
          },
        );
      });

  Future<RapidTransferResult> rapidTransfer(
    BrowseSession session,
    String parent,
    RapidTransferFile file, {
    Future<void> Function()? beforeWrite,
    Future<void> Function(RapidTransferResult)? onSaved,
    Future<void> Function()? onNotSubmitted,
  }) => withWriteTarget(
    session,
    parent,
    file.name,
    () => withSession(session, () async {
      require(
        session.canManageFiles &&
            connector(session.platform).canRapidTransferTo(session),
        '目标网盘不支持秒传',
      );
      final owner = credential(session.platform);
      return RequestScope.guarded(
        () async {
          final attempt = WriteRequestScope();
          RapidTransferResult result;
          try {
            RequestScope.checkpoint();
            await beforeWrite?.call();
            RequestScope.checkpoint();
            result = await attempt.run(
              () => connector(
                session.platform,
              ).rapidTransfer(session, parent, file, owner),
            );
          } catch (error) {
            if (!attempt.mayHaveWritten ||
                error is RapidTransferUnavailable && !error.mayHaveSaved) {
              await onNotSubmitted?.call();
            }
            rethrow;
          }
          // Keep a received acknowledgement even if cancellation followed it.
          await onSaved?.call(result);
          RequestScope.checkpoint();
          return result;
        },
        () {
          ensureAvailable(session.platform);
          require(
            sessionCredential(session)?.updatedAt == owner.updatedAt,
            '目标账号已变化，请重新打开文件列表',
          );
        },
      );
    }),
  );

  Future<BrowseSession> reopenTransferSource(BrowseSession previous) =>
      withSession(previous, () async {
        if (previous.mode == BrowseMode.personal) return reopenSpace(previous);
        final link = previous.sourceLink;
        require(link != null, '分享信息已失效，请重新解析');
        final fresh = await share(
          link!,
          baiduRoute: BaiduShareRoute.fromSession(previous),
          parserSiteId: previous.meta('parserSiteId').isEmpty
              ? null
              : previous.meta('parserSiteId'),
          parserPasswordGrant: previous.meta('parserPasswordGrant'),
          ctfileAccessPass: previous.meta('ctfileAccessPass').isEmpty
              ? null
              : previous.meta('ctfileAccessPass'),
        );
        return QuarkShareTransfer.inherit(
          previous,
          fresh.withLink(link).withAccount(previous.accountId),
        );
      });

  Future<CloudFile> upload(
    BrowseSession session,
    String parent,
    UploadFile source, {
    UploadProgressCallback? onProgress,
    Future<void> Function()? beforeWrite,
    Future<void> Function(CloudFile)? onSaved,
    Future<void> Function()? onNotSubmitted,
    Future<void> Function(String)? onAcceptedId,
  }) => _writeFile(
    session,
    parent,
    source.name,
    (provider, account) {
      require(provider.canUploadTo(session, parent), '当前目录不支持上传，请先进入代码目录或发布附件');
      return provider.upload(
        session,
        parent,
        source.guarded(RequestScope.checkpoint),
        account,
        onProgress: onProgress,
      );
    },
    beforeWrite: beforeWrite,
    onSaved: onSaved,
    onNotSubmitted: onNotSubmitted,
    onAcceptedId: onAcceptedId,
  );

  Future<CloudFile> _writeFile(
    BrowseSession session,
    String parent,
    String name,
    Future<CloudFile> Function(CloudConnector, Credential) action, {
    Future<void> Function()? beforeWrite,
    Future<void> Function(CloudFile)? onSaved,
    Future<void> Function()? onNotSubmitted,
    Future<void> Function(String)? onAcceptedId,
  }) => withWriteTarget(
    session,
    parent,
    name,
    () => withSession(session, () async {
      require(session.canManageFiles, '请在个人网盘中执行此操作');
      require(
        name.trim().isNotEmpty &&
            name != '.' &&
            name != '..' &&
            !RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(name),
        '文件或文件夹名称无效',
      );
      final account = credential(session.platform),
          provider = connector(session.platform);
      void guard() {
        ensureAvailable(session.platform);
        require(
          vault.credential(session.platform)?.updatedAt == account.updatedAt,
          '账号已变化，请重新打开文件列表',
        );
      }

      return RequestScope.guarded(() async {
        RequestScope.checkpoint();
        final existing = await provider.list(session, parent, account);
        require(
          !existing.any(
            (entry) => entry.name.toLowerCase() == name.toLowerCase(),
          ),
          '目录中已有同名项目，请更改名称后重试',
        );
        final attempt = WriteRequestScope(onAcceptedId: onAcceptedId);
        CloudFile result;
        try {
          RequestScope.checkpoint();
          await beforeWrite?.call();
          RequestScope.checkpoint();
          result = await attempt.run(() => action(provider, account));
        } catch (_) {
          if (!attempt.mayHaveWritten) await onNotSubmitted?.call();
          rethrow;
        }
        await onSaved?.call(result);
        RequestScope.checkpoint();
        return result;
      }, guard);
    }),
  );

  BrowseSession _bindNewDownloadSession(BrowseSession session) {
    // A share opened before login is pinned to an empty owner. New downloads
    // can use the newly selected account; stored tasks keep their original owner.
    if (session.platform == CloudPlatform.quark &&
        session.mode == BrowseMode.share &&
        session.accountId == '' &&
        !PublicShareRoute.uses(session) &&
        vault is Vault) {
      final accounts = vault as Vault;
      final owner = accounts.activeAccountId(session.platform);
      if (accounts.credentialFor(session.platform, owner) != null) {
        return session.withAccount(owner);
      }
    }
    return session;
  }

  DownloadSpec planDownload(BrowseSession session, CloudFile file) {
    session = _bindNewDownloadSession(session);
    return withSession(session, () {
      ensureAvailable(session.platform);
      RequestScope.checkpoint();
      require(file.id.isNotEmpty && !file.isDirectory, '下载文件信息不完整');
      final account = session.mode == BrowseMode.personal
          ? credential(session.platform)
          : vault.credential(session.platform);
      return DownloadSpec(
        url: '',
        fileName: file.displayName,
        expectedSize: session.platform.exactFileSize ? file.size : 0,
        profile: PublicShareRoute.uses(session)
            ? PublicShareRoute.profile(session.platform)
            : null,
        checksumType: file.hashType,
        checksumValue: file.hashValue,
        source: DownloadOrigin(
          bindSession(session),
          file,
          account?.updatedAt,
        ).toJson(),
      );
    });
  }

  Future<DownloadSpec> prepare(BrowseSession session, CloudFile file) =>
      _prepare(_bindNewDownloadSession(session), file, playback: false);

  /// Cross-cloud tasks keep the source account selected at enqueue time.
  Future<DownloadSpec> prepareTransfer(BrowseSession session, CloudFile file) =>
      withSession(session, () {
        if (session.mode != BrowseMode.share ||
            !{
              CloudPlatform.quark,
              CloudPlatform.uc,
            }.contains(session.platform)) {
          return _prepare(session, file, playback: false);
        }
        final bound = bindSession(session);
        final revision = vault.credential(session.platform)?.updatedAt;
        // A queued entry keeps its original file token, even after the batch
        // reopens its share. Renew the session and file together just before
        // downloading, under the queued account and the existing read budget.
        return _prepareReads(bound, revision, () async {
          final restored = await restoreOrigin(
            DownloadOrigin(bound, file, revision),
          );
          return _prepare(restored.session, restored.file, playback: false);
        });
      });

  Future<DownloadSpec> preparePlayback(BrowseSession session, CloudFile file) =>
      _prepare(session, file, playback: true);

  Future<DownloadSpec> prepareUcPlayable(
    BrowseSession session,
    CloudFile file,
  ) => _prepare(session, file, playback: false, ucPlayable: true);

  Future<DownloadSpec> _prepare(
    BrowseSession session,
    CloudFile file, {
    required bool playback,
    bool ucPlayable = false,
    UcVideoDownload? ucVideo,
  }) => withSession(
    session,
    () => _prepareBound(
      bindSession(session),
      file,
      playback: playback,
      ucPlayable: ucPlayable,
      ucVideo: ucVideo,
    ),
  );

  Future<DownloadSpec> _prepareBound(
    BrowseSession session,
    CloudFile file, {
    required bool playback,
    bool ucPlayable = false,
    UcVideoDownload? ucVideo,
  }) async {
    ensureAvailable(session.platform);
    RequestScope.checkpoint();
    final c = session.mode == BrowseMode.personal
        ? credential(session.platform)
        : vault.credential(session.platform);
    final revision = c?.updatedAt;
    final staged = <DownloadCleanup>[];
    return _prepareReads(
      session,
      revision,
      () => runZoned(() async {
        try {
          final provider = connector(session.platform);
          require(!ucPlayable || provider is UcConnector, '可播放版本下载仅支持 UC 网盘');
          final result = await (ucPlayable
              ? (provider as UcConnector).downloadPlayable(
                  session,
                  file,
                  c,
                  resolution: ucVideo?.resolution,
                )
              : session.platform != CloudPlatform.baidu &&
                    PublicShareRoute.uses(session)
              ? publicParser.download(session, file)
              : playback
              ? provider.playback(session, file, c)
              : provider.download(session, file, c));
          if (ucVideo != null) {
            require(
              ucVideo.sameAs(UcVideoDownload.fromSpec(result)!),
              'UC 可播放版本的画质或大小已变化，无法续传，请重新创建下载任务',
            );
          }
          try {
            ensureAvailable(session.platform);
          } catch (_) {
            await cleanups.ready(result.cleanup);
            rethrow;
          }
          if (RequestScope.current?.isCancelled == true) {
            await cleanups.ready(result.cleanup);
            RequestScope.checkpoint();
          }
          if (vault.credential(session.platform)?.updatedAt != revision) {
            await cleanups.ready(result.cleanup);
            throw const AppException('账号已变化，请重新打开文件列表');
          }
          if (session.platform == CloudPlatform.uc && result.guestDownload ||
              session.platform == CloudPlatform.quark &&
                  result.cleanup == null) {
            // Recovery can succeed without a temporary transfer after an
            // account attempt staged one. Retry any remaining cleanup safely.
            for (final cleanup in staged) {
              await cleanups.ready(cleanup);
            }
          }
          cleanups.retain(result.cleanup);
          return result.copyWith(
            headers: PublicShareRoute.uses(session)
                ? result.headers
                : browserUa.headers(session.platform, result.headers),
            source: {
              ...DownloadOrigin(session, file, revision).toJson(),
              if (ucPlayable) 'ucVideo': result.source!['ucVideo'],
              if (provider is BaiduConnector &&
                  result.source?['baiduTransfer'] != null)
                'baiduTransfer': result.source!['baiduTransfer'],
            },
          );
        } catch (_) {
          for (final cleanup in staged) {
            await cleanups.ready(cleanup);
          }
          rethrow;
        }
      }, zoneValues: {_preparationKey: staged}),
      playback: playback,
    );
  }

  Future<DownloadSpec> _prepareReads(
    BrowseSession session,
    int? revision,
    Future<DownloadSpec> Function() action, {
    String phase = 'prepare',
    bool playback = false,
  }) async {
    if (Zone.current[_readPreparationKey] == true) return action();
    final context = DownloadRequestContext.current;
    final ref = DiagnosticLog.reference(context?.id ?? newId());
    final clock = Stopwatch()..start();
    final event = playback ? 'playback.prepare' : 'download.prepare';
    final fields = <String, Object?>{
      'ref': ref,
      'platform': session.platform.key,
      'phase': phase,
    };
    void checkpoint() {
      RequestScope.checkpoint();
      ensureAvailable(session.platform);
      final account = vault.credential(session.platform);
      if (revision != null && account == null) {
        throw AccountLoginRequired('请先登录${session.platform.label}');
      }
      require(account?.updatedAt == revision, '账号已变化，请重新打开文件列表');
    }

    final scope = ReadRetryScope(
      retries:
          context?.retries ??
          preparationRetries?.call() ??
          defaultDownloadRetries,
      checkpoint: checkpoint,
      wait: retryWait ?? RequestScope.wait,
      onRetry: (attempt) async {
        DiagnosticLog.event(
          '$event.retry',
          fields: {
            ...fields,
            'stage': OperationProgress.currentStage?.name,
            'attempt': attempt.number,
            'waitMs': attempt.delay.inMilliseconds,
            'kind': attempt.failure.kind,
            'status': attempt.failure.status ?? 0,
          },
        );
        await context?.onRetry?.call(attempt.delay);
      },
    );
    DiagnosticLog.event('$event.start', fields: fields);
    try {
      checkpoint();
      final result = await scope.run(
        () => runZoned(action, zoneValues: {_readPreparationKey: true}),
      );
      DiagnosticLog.event(
        '$event.ready',
        fields: {...fields, 'elapsedMs': clock.elapsedMilliseconds},
      );
      return result;
    } catch (error, stack) {
      if (RequestScope.current?.isCancelled == true) {
        DiagnosticLog.event('$event.cancelled', fields: fields);
      } else {
        DiagnosticLog.error(
          '$event.failed',
          error,
          stack,
          fields: {
            ...fields,
            'elapsedMs': clock.elapsedMilliseconds,
            if (error is HttpRequestFailure) 'kind': error.kind,
            if (error is HttpRequestFailure) 'status': error.status ?? 0,
          },
        );
      }
      rethrow;
    }
  }

  Future<DownloadSpec> refresh(DownloadSpec previous) => _continue(() async {
    require(previous.source != null, '下载地址已失效，请重新添加链接');
    final origin = DownloadOrigin.fromJson(previous.source!);
    return _withAccount(
      origin.session.platform,
      _ownerForRevision(
        origin.session.platform,
        origin.accountRevision,
        origin.session.accountId,
      ),
      () => _prepareReads(
        origin.session,
        origin.accountRevision,
        () async {
          final provider = connector(origin.session.platform);
          if (provider is BaiduConnector &&
              origin.session.mode == BrowseMode.share &&
              !BaiduShareRoute.usesPublicParser(origin.session) &&
              !previous.needsPreparation) {
            final reused = await provider.refreshTransfer(
              previous,
              credential(origin.session.platform),
            );
            if (reused != null) {
              RequestScope.checkpoint();
              ensureAvailable(origin.session.platform);
              require(
                vault.credential(origin.session.platform)?.updatedAt ==
                    origin.accountRevision,
                '帐号已变化，请重新打开文件列表',
              );
              cleanups.retain(reused.cleanup);
              return reused;
            }
          }
          final restored = await restoreOrigin(origin);
          final ucVideo = UcVideoDownload.fromSpec(previous);
          require(
            ucVideo == null || origin.session.platform == CloudPlatform.uc,
            '下载来源与视频画质信息不一致',
          );
          return (await _prepare(
            restored.session,
            restored.file,
            playback: false,
            ucPlayable: ucVideo != null,
            ucVideo: ucVideo,
          )).copyWith(
            fileName: previous.fileName,
            relativePath: previous.relativePath,
            folderBatchId: previous.folderBatchId,
          );
        },
        phase: previous.needsPreparation ? 'prepare' : 'refresh',
      ),
    );
  });

  Future<DownloadSpec> refreshPlayback(DownloadOrigin origin) =>
      _continue(() async {
        final restored = await restoreOrigin(origin);
        return preparePlayback(restored.session, restored.file);
      });

  Future<DownloadSpec> continuePlayback(
    BrowseSession session,
    CloudFile file,
  ) => _continue(() => preparePlayback(session, file));

  /// Reopen the original share or personal directory with current credentials.
  /// History and expired downloads share the same identity checks and never
  /// try to replay a temporary transferred file that has already been cleaned.
  Future<({BrowseSession session, CloudFile file, List<CloudFile> siblings})>
  restoreOrigin(DownloadOrigin origin) => _withAccount(
    origin.session.platform,
    _ownerForRevision(
      origin.session.platform,
      origin.accountRevision,
      origin.session.accountId,
    ),
    () => _restoreOrigin(origin),
  );

  Future<({BrowseSession session, CloudFile file, List<CloudFile> siblings})>
  _restoreOrigin(DownloadOrigin origin) async {
    ensureAvailable(origin.session.platform);
    final platform = origin.session.platform,
        current = vault.credential(origin.session.platform);
    RequestScope.checkpoint();
    if (origin.accountRevision != null && current == null) {
      throw AccountLoginRequired('请先登录${platform.label}');
    }
    require(
      origin.accountRevision == current?.updatedAt,
      '${platform.shortName}账号已更新，请从原文件列表重新打开一次',
    );
    require(origin.file.id.isNotEmpty && !origin.file.isDirectory, '播放文件信息不完整');
    final link = origin.session.sourceLink;
    BrowseSession session;
    if (origin.session.mode == BrowseMode.share) {
      require(
        link != null &&
            link.platform == platform &&
            link.kind == LinkKind.cloudShare,
        '原分享信息已缺失，请重新解析分享链接',
      );
      session = await share(
        link!,
        preferQuarkMobileTransfer: QuarkShareTransfer.prefersMobile(
          origin.session,
        ),
        baiduRoute: BaiduShareRoute.fromSession(origin.session),
        parserSiteId: origin.session.meta('parserSiteId').isEmpty
            ? null
            : origin.session.meta('parserSiteId'),
        parserPasswordGrant: origin.session.meta('parserPasswordGrant'),
        ctfileAccessPass: origin.session.meta('ctfileAccessPass').isEmpty
            ? null
            : origin.session.meta('ctfileAccessPass'),
      );
    } else {
      session = await reopenSpace(origin.session);
    }
    RequestScope.checkpoint();
    require(
      origin.accountRevision == vault.credential(platform)?.updatedAt,
      '账号已变化，请重新打开文件',
    );
    final parent = origin.file.parentId == origin.session.rootId
        ? session.rootId
        : origin.file.parentId;
    List<CloudFile> files;
    try {
      files = await list(session, parent);
    } on AppException catch (error) {
      // Older share tasks stored the owner's physical parent for root entries.
      // Recover only an exact file match in the current share's root.
      final invalidShareParent =
          platform == CloudPlatform.quark &&
              error.message.trimLeft().startsWith('文件没有被分享') ||
          platform == CloudPlatform.xunlei &&
              error is XunleiShareParentUnavailable ||
          platform == CloudPlatform.guangya &&
              error is GuangyaApiException &&
              error.code == '143';
      final isRoot =
          parent == session.rootId ||
          platform == CloudPlatform.quark &&
              parent.ifEmpty('0') == session.rootId.ifEmpty('0');
      if (!invalidShareParent || session.mode != BrowseMode.share || isRoot) {
        rethrow;
      }
      RequestScope.checkpoint();
      final rootFiles = await list(session, session.rootId);
      if (!rootFiles.any((f) => !f.isDirectory && f.id == origin.file.id)) {
        rethrow;
      }
      files = rootFiles;
      DiagnosticLog.event(
        '${platform.name}.share_parent_recovered',
        fields: {
          'ref': DiagnosticLog.reference(
            DownloadRequestContext.current?.id ?? origin.file.id,
          ),
        },
      );
    }
    final fresh = files
        .where((f) => !f.isDirectory && f.id == origin.file.id)
        .firstOrNull;
    require(fresh != null, '源文件已移动、删除或分享已失效，请重新打开文件列表');
    require(
      !(origin.file.size > 0 &&
              fresh!.size > 0 &&
              origin.file.size != fresh.size) &&
          !(origin.file.hashValue?.isNotEmpty == true &&
              fresh!.hashValue?.isNotEmpty == true &&
              origin.file.hashType == fresh.hashType &&
              origin.file.hashValue!.toLowerCase() !=
                  fresh.hashValue!.toLowerCase()),
      '源文件内容已变化，请从文件列表重新打开',
    );
    require(
      origin.accountRevision == vault.credential(platform)?.updatedAt,
      '账号已变化，请重新打开文件',
    );
    RequestScope.checkpoint();
    return (session: session, file: fresh!, siblings: files);
  }

  Future<List<(CloudFile, String, String)>> collect(
    BrowseSession session,
    List<CloudFile> selected,
  ) async {
    ensureAvailable(session.platform);
    final result = <(CloudFile, String, String)>[], visited = <String>{};
    final watch = Stopwatch()..start();
    Future<void> walk(
      CloudFile file,
      String relative,
      int depth,
      String folderBatchId,
    ) async {
      RequestScope.checkpoint();
      require(depth <= 32 && result.length < 10000, '目录层级或文件数量过多，请分批下载');
      require(
        connector(session.platform).canDownloadFile(session, file),
        '请先进入代码目录或发布附件列表再选择下载，也可下载仓库源码 ZIP',
      );
      if (!file.isDirectory) {
        result.add((file, relative, folderBatchId));
        if (result.length % 128 == 0) await RequestScope.wait(Duration.zero);
        return;
      }
      final id = directoryId(session, file);
      if (!visited.add(id)) return;
      final directory = safeFileName(file.displayName);
      final next = relative.isEmpty ? directory : '$relative/$directory';
      for (final child in await list(session, id)) {
        await walk(child, next, depth + 1, folderBatchId);
      }
    }

    for (final file in selected) {
      await walk(file, '', 0, file.isDirectory ? newId() : '');
    }
    DiagnosticLog.event(
      'download.files_collected',
      fields: {
        'platform': session.platform.key,
        'files': result.length,
        'folders': visited.length,
        'elapsedMs': watch.elapsedMilliseconds,
      },
    );
    return result;
  }
}
