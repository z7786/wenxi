import 'dart:async';
import '../core/json.dart';
import '../domain/playback.dart';
import '../domain/playback_source.dart';
import '../domain/torrent.dart';
import 'state_store.dart';

class PlaybackStore {
  PlaybackStore(this.store);
  final StateStore store;
  static final _pendingBookmarks = Expando<Map<String, PlaybackBookmark>>(
    'playback.pending',
  );
  static final _writes = Expando<Map<String, _BookmarkWrite>>(
    'playback.writes',
  );
  static final _removals = Expando<Map<String, Object>>('playback.removals');
  static final _pendingBrightness =
      Expando<Map<String, ({double value, Object token})>>(
        'playback.brightness',
      );
  static const historyLimit = 200;
  static const torrentCacheBytes = 16 * 1024 * 1024;
  bool get historyHidden => store.data.boolean('playbackHistoryHidden');
  Future<void> setHistoryHidden(bool hidden) =>
      store.put('playbackHistoryHidden', hidden);

  List<PlaybackRecord> get recent {
    final bookmarks = {
      for (final entry in store.data.obj('playbackHistory').entries)
        if (entry.value is Map &&
            _removals[store]?.containsKey(entry.key) != true)
          entry.key: PlaybackBookmark.fromJson(asJson(entry.value)),
      ...?_pendingBookmarks[store],
    };
    final records = [
      for (final entry in bookmarks.entries)
        PlaybackRecord(entry.key, entry.value),
    ]..sort((a, b) => b.bookmark.updatedAt.compareTo(a.bookmark.updatedAt));
    return records.take(historyLimit).toList();
  }

  PlaybackPreferences get preferences =>
      PlaybackPreferences.fromJson(store.data.obj('playbackPreferences'));
  PlaybackBookmark? bookmark(String key) {
    final pending = _pendingBookmarks[store]?[key];
    if (pending != null) return pending;
    if (_removals[store]?.containsKey(key) == true) return null;
    final value = store.data.obj('playbackHistory')[key];
    return value is Map ? PlaybackBookmark.fromJson(asJson(value)) : null;
  }

  Future<void> savePreferences(PlaybackPreferences value) =>
      store.put('playbackPreferences', value.toJson());

  bool remembersFolder(String? key) =>
      key != null &&
      store.data.obj('playbackFolders').obj(key).boolean('enabled', true);

  double? brightnessFor(String? key) {
    if (!remembersFolder(key)) return null;
    final pending = _pendingBrightness[store]?[key];
    if (pending != null) return pending.value;
    final value = store.data
        .obj('playbackFolders')
        .obj(key!)
        .number('brightness', double.nan);
    return value.isFinite ? value.clamp(0, 1).toDouble() : null;
  }

  Future<void> saveBrightness(String? key, double value) {
    if (!remembersFolder(key) || !value.isFinite) return Future.value();
    final folderKey = key!;
    final pending = (value: value.clamp(0, 1).toDouble(), token: Object());
    final values = _pendingBrightness[store] ??= {};
    // A newly opened player can restore the last gesture before disk I/O ends.
    values[folderKey] = pending;
    return store
        .change((draft) {
          final folders = draft.obj('playbackFolders');
          final folder = folders.obj(folderKey);
          if (!folder.boolean('enabled', true)) return;
          folder['brightness'] = pending.value;
          _putFolder(draft, folders, folderKey, folder);
        })
        .whenComplete(() {
          if (identical(values[folderKey]?.token, pending.token)) {
            values.remove(folderKey);
          }
        });
  }

  PlaybackPreferences preferencesFor(String? key) {
    if (!remembersFolder(key)) return preferences;
    final overrides = store.data
        .obj('playbackFolders')
        .obj(key!)
        .obj('preferences');
    return PlaybackPreferences.fromJson({
      ...preferences.toJson(),
      for (final entry in overrides.entries)
        if (playbackFolderFields.contains(entry.key)) entry.key: entry.value,
    });
  }

  Json trackSelectionFor(String? key) => remembersFolder(key)
      ? store.data.obj('playbackFolders').obj(key!).obj('tracks')
      : {};

  Future<void> saveTrackSelection(String? key, Json tracks) async {
    if (!remembersFolder(key)) return;
    await store.change((draft) {
      final folders = draft.obj('playbackFolders'), folder = folders.obj(key!);
      if (!folder.boolean('enabled', true)) return;
      folder['tracks'] = tracks;
      _putFolder(draft, folders, key, folder);
    });
  }

  PlaybackPlaylistOrder orderFor(String? key) {
    if (!remembersFolder(key)) return PlaybackPlaylistOrder.source;
    final order = store.data.obj('playbackFolders').obj(key!).str('order');
    return PlaybackPlaylistOrder.values.firstWhere(
      (value) => value.name == order,
      orElse: () => PlaybackPlaylistOrder.source,
    );
  }

  Future<void> rememberFolder(String key, bool enabled) =>
      store.change((draft) {
        final folders = draft.obj('playbackFolders');
        final value = folders.obj(key)..['enabled'] = enabled;
        _putFolder(draft, folders, key, value);
      });

  Future<void> saveOrder(String? key, PlaybackPlaylistOrder order) async {
    if (!remembersFolder(key)) return;
    await store.change((draft) {
      final folders = draft.obj('playbackFolders');
      final value = folders.obj(key!)..['order'] = order.name;
      _putFolder(draft, folders, key, value);
    });
  }

  Future<void> saveEffectivePreferences(
    String? key,
    PlaybackPreferences value,
    PlaybackPreferences previous,
  ) => store.change((draft) {
    final global = PlaybackPreferences.fromJson(
      draft.obj('playbackPreferences'),
    ).toJson();
    final folders = draft.obj('playbackFolders');
    final folder = key == null ? <String, dynamic>{} : folders.obj(key);
    final remember = key != null && folder.boolean('enabled', true);
    final overrides = folder.obj('preferences');
    final before = previous.toJson();
    var folderChanged = false;
    for (final entry in value.toJson().entries) {
      if (encoded(entry.value) == encoded(before[entry.key])) continue;
      if (remember && playbackFolderFields.contains(entry.key)) {
        overrides[entry.key] = entry.value;
        folderChanged = true;
      } else {
        global[entry.key] = entry.value;
      }
    }
    draft['playbackPreferences'] = global;
    if (folderChanged) {
      folder['preferences'] = overrides;
      _putFolder(draft, folders, key!, folder);
    }
  });

  static void _putFolder(Json draft, Json folders, String key, Json value) {
    folders.remove(key);
    folders[key] = value;
    draft['playbackFolders'] = Map.fromEntries(
      folders.entries.skip(
        (folders.length - historyLimit).clamp(0, folders.length),
      ),
    );
  }

  VideoGeometry? videoGeometry(String key) {
    final value = store.data.obj('playbackVideoInfo')[key];
    return value is Map ? VideoGeometry.fromJson(asJson(value)) : null;
  }

  Future<void> saveVideoGeometry(String key, VideoGeometry geometry) =>
      store.change((draft) {
        final entries = draft.obj('playbackVideoInfo')..remove(key);
        entries[key] = geometry.toJson();
        draft['playbackVideoInfo'] = Map.fromEntries(
          entries.entries.skip(
            (entries.length - historyLimit).clamp(0, entries.length),
          ),
        );
      });
  Future<void> save(
    String key,
    PlaybackBookmark bookmark, {
    bool touch = false,
  }) {
    // A closing player can return before its durable write finishes. Every
    // PlaybackStore for this device sees the captured progress during that gap.
    final previous = this.bookmark(key);
    var source = bookmark.source ?? previous?.source;
    final oldSource = previous?.source;
    // Coalescing may replace a rich in-memory BT origin with a restored origin.
    // Retain auxiliary torrent data that an earlier queued save would persist.
    if (source?.kind == PlaybackSourceKind.torrent &&
        oldSource?.kind == PlaybackSourceKind.torrent &&
        source!.torrentHash == oldSource!.torrentHash &&
        (oldSource.torrentData.isNotEmpty ||
            oldSource.torrentFiles.isNotEmpty)) {
      source = PlaybackSource.torrent(
        source.torrentHash,
        TorrentFile(source.torrentIndex, source.path, source.size),
        torrentData: source.torrentData.isNotEmpty
            ? source.torrentData
            : oldSource.torrentData,
        torrentFiles: {
          for (final file in oldSource.torrentFiles) file.index: file,
          for (final file in source.torrentFiles) file.index: file,
        }.values.toList(),
      );
    }
    final pending = PlaybackBookmark(
      position: bookmark.position,
      duration: bookmark.duration,
      updatedAt: bookmark.updatedAt,
      completed: bookmark.completed,
      name: bookmark.name,
      source: source,
    );
    final bookmarks = _pendingBookmarks[store] ??= {};
    final writes = _writes[store] ??= {};
    if (!touch &&
        _sameProgress(previous, pending) &&
        !_needsTorrentCache(pending.source)) {
      return writes[key]?.done.future ?? Future<void>.value();
    }
    bookmarks[key] = pending;
    final existing = writes[key];
    if (existing != null) {
      existing.latest = pending;
      return existing.done.future;
    }
    final write = writes[key] = _BookmarkWrite(pending);
    unawaited(_drain(key, write));
    return write.done.future;
  }

  static bool _sameProgress(PlaybackBookmark? a, PlaybackBookmark b) =>
      a != null &&
      a.position == b.position &&
      a.duration == b.duration &&
      a.completed == b.completed &&
      a.name == b.name &&
      (identical(a.source, b.source) ||
          encoded(a.source?.toJson()) == encoded(b.source?.toJson()));

  bool _needsTorrentCache(PlaybackSource? source) {
    if (source == null ||
        source.kind != PlaybackSourceKind.torrent ||
        source.torrentData.isEmpty) {
      return false;
    }
    final cached = store.data.obj('playbackTorrents').obj(source.torrentHash);
    if (cached.str('data') != source.torrentData) return true;
    final files = {for (final f in cached.list('files')) f.integer('index'): f};
    return source.torrentFiles.any(
      (f) =>
          files[f.index]?.str('path') != f.path ||
          files[f.index]?.integer('size') != f.size,
    );
  }

  Future<void> _drain(String key, _BookmarkWrite write) async {
    final writes = _writes[store]!;
    try {
      while (identical(writes[key], write)) {
        PlaybackBookmark? committed;
        await _save(key, () {
          // Removal/clear invalidates queued writes, including across stores.
          if (!identical(writes[key], write)) return null;
          return committed = write.latest;
        });
        if (identical(committed, write.latest)) break;
      }
      write.done.complete();
    } catch (error, stack) {
      write.done.completeError(error, stack);
    } finally {
      if (identical(writes[key], write)) {
        writes.remove(key);
        _pendingBookmarks[store]?.remove(key);
      }
    }
  }

  Future<void> _save(String key, PlaybackBookmark? Function() latest) =>
      store.change((draft) {
        final bookmark = latest();
        if (bookmark == null) return;
        final history = draft.obj('playbackHistory');
        final previous = asJson(history[key]);
        history[key] = {
          ...bookmark.toJson(),
          if (bookmark.source == null && previous['source'] is Map)
            'source': previous['source'],
        };
        final entries = history.entries.toList()
          ..sort(
            (a, b) => asJson(b.value)
                .integer('updatedAt')
                .compareTo(asJson(a.value).integer('updatedAt')),
          );
        draft['playbackHistory'] = Map.fromEntries(entries.take(historyLimit));
        final source = bookmark.source;
        if (source?.kind == PlaybackSourceKind.torrent &&
            source!.torrentData.isNotEmpty) {
          final cache = draft.obj('playbackTorrents');
          final previous = asJson(cache.remove(source.torrentHash));
          final files = <int, Json>{
            for (final file in previous.list('files'))
              file.integer('index'): file,
            for (final file in source.torrentFiles)
              file.index: {
                'index': file.index,
                'path': file.path,
                'size': file.size,
              },
          };
          cache[source.torrentHash] = {
            'hash': source.torrentHash,
            'data': source.torrentData,
            'files': files.values.toList(),
          };
          draft['playbackTorrents'] = cache;
        }
        _pruneTorrents(draft);
      });
  static void _pruneTorrents(Json draft) {
    final used = draft
        .obj('playbackHistory')
        .values
        .map((value) => asJson(value).obj('source'))
        .where((value) => value.str('kind') == 'torrent')
        .map((value) => value.str('hash'))
        .toSet();
    final cache = draft.obj('playbackTorrents')
      ..removeWhere((key, _) => !used.contains(key));
    var bytes = 0;
    final keep = <String>{};
    for (final entry in cache.entries.toList().reversed) {
      final length = asJson(entry.value).str('data').length;
      if (bytes + length > torrentCacheBytes) continue;
      bytes += length;
      keep.add(entry.key);
    }
    cache.removeWhere((key, _) => !keep.contains(key));
    if (cache.isEmpty) {
      draft.remove('playbackTorrents');
    } else {
      draft['playbackTorrents'] = cache;
    }
  }

  Future<void> opened(String key, String name, PlaybackSource? source) async {
    // Legacy callers without a restorable origin keep their existing progress
    // behavior. A newly opened media with an origin is visible immediately.
    if (source == null) return;
    final previous = bookmark(key);
    await save(
      key,
      PlaybackBookmark(
        name: name,
        source: source,
        position: previous?.position ?? Duration.zero,
        duration: previous?.duration ?? Duration.zero,
        completed: previous?.completed ?? false,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
      touch: true,
    );
  }

  Future<void> remove(String key) {
    final token = Object();
    final removals = _removals[store] ??= {};
    removals[key] = token;
    _writes[store]?.remove(key);
    _pendingBookmarks[store]?.remove(key);
    return store
        .change((draft) {
          draft['playbackHistory'] = draft.obj('playbackHistory')..remove(key);
          draft['playbackVideoInfo'] = draft.obj('playbackVideoInfo')
            ..remove(key);
          _pruneTorrents(draft);
        })
        .whenComplete(() {
          if (identical(removals[key], token)) removals.remove(key);
        });
  }

  Future<void> clearHistory() {
    final token = Object();
    final removals = _removals[store] ??= {};
    for (final key in {
      ...store.data.obj('playbackHistory').keys,
      ...?_pendingBookmarks[store]?.keys,
      ...?_writes[store]?.keys,
    }) {
      removals[key] = token;
    }
    _writes[store]?.clear();
    _pendingBookmarks[store]?.clear();
    return store
        .change((draft) {
          draft['playbackHistory'] = <String, dynamic>{};
          draft.remove('playbackVideoInfo');
          draft.remove('playbackTorrents');
        })
        .whenComplete(
          () => removals.removeWhere((_, value) => identical(value, token)),
        );
  }
}

class _BookmarkWrite {
  _BookmarkWrite(this.latest);
  PlaybackBookmark latest;
  final done = Completer<void>();
}
