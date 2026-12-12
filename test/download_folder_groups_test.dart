import 'package:asterlink/domain/downloads.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/download/download_folder_groups.dart';
import 'package:flutter_test/flutter_test.dart';

DownloadTask _file(
  String id, {
  String batch = '',
  String owner = 'a',
  String share = 'share-a',
  String path = '剧集/一季',
  String destination = 'downloads',
  DownloadStatus status = DownloadStatus.paused,
  int total = 100,
  int expectedSize = 0,
  int downloaded = 20,
  Map<String, dynamic>? torrent,
}) => DownloadTask(
  id: id,
  createdAt: 1,
  destination: destination,
  status: status,
  total: total,
  downloaded: downloaded,
  spec: DownloadSpec(
    url: 'https://example.invalid/$id',
    fileName: '$id.mp4',
    relativePath: path,
    folderBatchId: batch,
    expectedSize: expectedSize,
    torrent: torrent,
    source: {
      'platform': 'Quark',
      'session': {
        'mode': 'share',
        'metadata': {'accountId': owner, 'stoken': 'token-$id'},
        'sourceLink': {'shareId': share},
      },
    },
  ),
);

void main() {
  test('legacy folders use a stable source and destination', () {
    final files = indexDownloadFolders([
      _file('a'),
      _file('b', path: r'剧集\二季'),
      _file('c', owner: 'b'),
      _file('d', share: 'share-b'),
      _file('e', destination: 'other-downloads'),
      _file('single', path: ''),
      _file('torrent', torrent: {'hash': 'fixture', 'index': 0}),
    ]);
    expect(files['a']!.name, '剧集');
    expect(files['b'], same(files['a']));
    expect(files.values.toSet(), hasLength(4));
    expect(files, isNot(contains('single')));
    expect(files, isNot(contains('torrent')));
  });

  test('each new folder selection survives restore with its own ID', () {
    final saved = DownloadTask.fromJson(_file('a', batch: 'first').toJson());
    final files = indexDownloadFolders([
      saved,
      _file('b', batch: 'first', path: '剧集/二季'),
      _file('c', batch: 'second'),
    ]);
    expect(files['a']!.id, 'first');
    expect(files['b'], same(files['a']));
    expect(files['c'], isNot(same(files['a'])));
  });

  test('folder progress is weighted by bytes when sizes are known', () {
    final group = indexDownloadFolders([
      _file('a', status: DownloadStatus.completed),
      _file('b', total: 0, expectedSize: 300, downloaded: 100),
    ])['a']!;
    expect(group.summary.progress, .5);
    expect(group.summary.completed, 1);
  });

  test(
    'unknown sizes fall back to completed files and 100% requires all files',
    () {
      final group = indexDownloadFolders([
        _file('a', status: DownloadStatus.completed),
        _file('b', total: 0, status: DownloadStatus.failed),
      ])['a']!;
      expect(group.summary.progress, .5);
      expect(group.summary.failed, 1);
      group.tasks[1] = _file('b', downloaded: 100);
      expect(group.summary.progress, .99);
      group.tasks[1] = _file('b', status: DownloadStatus.completed);
      expect(group.summary.progress, 1);
    },
  );
}
