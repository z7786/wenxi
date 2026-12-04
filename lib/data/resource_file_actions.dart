import '../core/json.dart';
import '../domain/downloads.dart';
import '../domain/models.dart';
import '../domain/resource_search.dart';
import 'cloud_repository.dart';
import 'http.dart';
import 'resource_pool_preview.dart';
import 'resource_search_api.dart';

/// Only a search-result browser attaches this route to directly selected files.
/// Directory operations and ordinary cloud/share browsers retain their routes.
class ResourceFileActions {
  static const _sourceKey = 'resourceSearchFile';

  static bool owns(DownloadSpec spec) => spec.source?[_sourceKey] is Map;

  static DownloadSpec planDownload(
    ResourcePoolPreview pool,
    BrowseSession session,
    CloudFile file, {
    required String parentId,
  }) {
    final selected = CloudFile.fromJson({
      ...file.toJson(),
      'parentId': parentId,
    });
    final spec = pool.cloud.planDownload(session, selected);
    if (!pool.appliesToFileActions || session.mode != BrowseMode.share) {
      return spec;
    }
    return spec.copyWith(
      source: {
        ...spec.source!,
        _sourceKey: {
          'url': pool.source.url,
          'title': pool.source.title,
          'password': pool.source.password,
          'open_ticket': pool.source.openTicket,
          'pool_supported': true,
        },
      },
    );
  }

  /// Resolve when the queue starts, not while adding tasks. Keep the original
  /// share as the durable origin so an expired pool share cannot strand a task.
  static Future<DownloadSpec> refreshDownload(
    DownloadSpec previous, {
    required CloudRepository cloud,
    required ResourceSearchApi api,
  }) async {
    final origin = DownloadOrigin.fromJson(previous.source!);
    final hit = ResourceSearchHit.fromRaw(previous.source![_sourceKey]);
    require(
      origin.session.mode == BrowseMode.share &&
          !origin.file.isDirectory &&
          hit.poolSupported &&
          hit.recommendationId == 0 &&
          hit.platform == origin.session.platform,
      '搜索下载来源无效，请从搜索结果重新添加',
    );
    return cloud.withSession(origin.session, () async {
      final restored = await cloud.restoreOrigin(origin);
      final parentId = origin.file.parentId == origin.session.rootId
          ? restored.session.rootId
          : origin.file.parentId;
      final selected = CloudFile.fromJson({
        ...restored.file.toJson(),
        'parentId': parentId,
      });
      final pool = ResourcePoolPreview(source: hit, api: api, cloud: cloud);
      final target = await pool.resolveInCurrentScope(
        restored.session,
        selected,
        const [],
        sourceParentId: parentId,
      );
      RequestScope.checkpoint();
      final prepared = await cloud.prepare(target.session, target.file);
      return prepared.copyWith(
        fileName: previous.fileName,
        relativePath: previous.relativePath,
        source: {
          ...DownloadOrigin(
            restored.session,
            selected,
            origin.accountRevision,
          ).toJson(),
          _sourceKey: previous.source![_sourceKey],
        },
      );
    });
  }

  static Future<void> save(
    ResourcePoolPreview pool,
    BrowseSession original,
    List<CloudFile> files,
    String directory, {
    BrowseSession? destination,
    required String Function(CloudFile) parentId,
    required void Function(List<CloudFile>) onSaved,
  }) async {
    final cloud = pool.cloud;
    if (!pool.appliesToFileActions || original.mode != BrowseMode.share) {
      await cloud.saveShare(
        original,
        files,
        directory,
        destination: destination,
      );
      onSaved(files);
      return;
    }
    final unchanged = <CloudFile>[];
    final replaced = <(CloudFile, PoolPreviewTarget)>[];
    var remainingUseOriginal = false;
    // Resolve before any writes to the user's destination. A failed grant or
    // cancelled dialog must not leave a partially started personal save.
    for (final file in files) {
      RequestScope.checkpoint();
      if (file.isDirectory || remainingUseOriginal) {
        unchanged.add(file);
        continue;
      }
      final target = await pool.resolveInCurrentScope(
        original,
        file,
        const [],
        sourceParentId: parentId(file),
      );
      if (identical(target.session, original)) {
        unchanged.add(file);
        remainingUseOriginal = {
          'daily_limit',
          'daily_pending',
        }.contains(target.policyReason);
      } else {
        replaced.add((file, target));
      }
    }
    if (unchanged.isNotEmpty) {
      RequestScope.checkpoint();
      await cloud.saveShare(
        original,
        unchanged,
        directory,
        destination: destination,
      );
      onSaved(unchanged);
    }
    for (final (source, target) in replaced) {
      RequestScope.checkpoint();
      await cloud.saveShare(
        target.session,
        [target.file],
        directory,
        destination: destination,
      );
      onSaved([source]);
    }
  }
}
