import '../core/json.dart';
import '../domain/downloads.dart';

class DownloadFolderGroup {
  DownloadFolderGroup(this.id, this.name);

  final Object id;
  final String name;
  final tasks = <DownloadTask>[];

  ({int completed, int failed, int speed, double progress}) get summary {
    var completed = 0, failed = 0, speed = 0, total = 0, downloaded = 0;
    var allSizesKnown = true;
    for (final task in tasks) {
      final done = task.status == DownloadStatus.completed;
      if (done) completed++;
      if (task.status == DownloadStatus.failed) failed++;
      if (task.active) speed += task.speed;
      final size = task.total > 0 ? task.total : task.spec.expectedSize;
      if (size > 0) {
        total += size;
        downloaded += done ? size : task.downloaded.clamp(0, size);
      } else if (!done) {
        allSizesKnown = false;
      }
    }
    final progress = completed == tasks.length
        ? 1.0
        : allSizesKnown && total > 0
        ? (downloaded / total).clamp(0.0, .99)
        : (completed / tasks.length).clamp(0.0, .99);
    return (
      completed: completed,
      failed: failed,
      speed: speed,
      progress: progress,
    );
  }
}

/// A folder's first path component is the directory the user selected.
({Object id, String name})? downloadFolder(DownloadTask task) {
  final spec = task.spec;
  if (spec.isTorrent || spec.profile == 'lan' || spec.relativePath.isEmpty) {
    return null;
  }
  final name = spec.relativePath
      .replaceAll('\\', '/')
      .split('/')
      .firstWhere((part) => part.isNotEmpty, orElse: () => '');
  if (name.isEmpty) return null;
  if (spec.folderBatchId.isNotEmpty) {
    return (id: spec.folderBatchId, name: name);
  }

  // Older records lack a batch ID. Use the stable parts of their source so
  // refreshing a login or share ticket does not change which folder they show.
  final source = spec.source ?? const <String, dynamic>{};
  final session = source['session'] is Map ? source.obj('session') : source;
  final metadata = session.obj('metadata');
  final link = session.obj(
    session.containsKey('sourceLink') ? 'sourceLink' : 'share',
  );
  final share = link
      .str('shareId')
      .ifEmpty(metadata.str('shareId'))
      .ifEmpty(link.str('normalizedUrl', link.str('url')));
  return (
    id: (
      name: name,
      destination: task.destination,
      platform: spec.platform,
      owner: metadata.str('accountId', session.str('accountId')),
      mode: session.str('mode'),
      root: share.isEmpty ? session.str('rootId') : '',
      drive: metadata.str('driveId'),
      family: metadata.str('familyId'),
      webdavRoot: metadata.str('webdavRoot'),
      share: share,
    ),
    name: name,
  );
}

Map<String, DownloadFolderGroup> indexDownloadFolders(
  List<DownloadTask> tasks,
) {
  final groups = <Object, DownloadFolderGroup>{};
  return {
    for (final task in tasks)
      if (downloadFolder(task) case (id: final id, name: final name))
        task.id: groups.putIfAbsent(id, () => DownloadFolderGroup(id, name))
          ..tasks.add(task),
  };
}
