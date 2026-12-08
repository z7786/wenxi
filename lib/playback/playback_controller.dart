import 'dart:async';
import '../diagnostics/app_log.dart';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:asterlink/playback/playback_state.dart';
import '../core/json.dart';
import '../core/operation_progress.dart';
import '../data/http.dart';
import '../data/playback_store.dart';
import '../domain/models.dart';
import '../domain/playback.dart';
import '../domain/playback_folder.dart';
import '../domain/playback_source.dart';
import 'media_backend.dart';
import 'playlist_order.dart';
import 'playback_sleep_timer.dart';
import 'playback_failure.dart';
import 'playback_runtime.dart';
import 'playback_decoder_recovery.dart';
import 'playback_selection.dart';
import 'subtitle_matching.dart';
import 'external_stream.dart';
import 'system_pip.dart';
import 'cast/cast_session.dart';
import 'cast/cast_network.dart';
import 'cast/cast_subtitles.dart';
import 'cast/dlna.dart';
import 'cast/cast_platform.dart';

part 'playback_cast.dart';
part 'playback_pip.dart';

CastSession _managedCastSession(CastDevice device, DownloadSpec source) =>
    CastSession(device, source, managePlatform: false);

typedef PreparePlayback =
    Future<DownloadSpec> Function(PlaybackEntry entry, RequestScope scope);

class _Session {
  _Session(
    this.entry,
    this.source,
    this.backend,
    this.hardwareAcceleration,
    this.selection,
  ) {
    selection.retain();
  }
  final PlaybackEntry entry;
  final DownloadSpec source;
  final PlaybackBackend backend;
  final bool hardwareAcceleration;
  final PlaybackSelection selection;
  late VoidCallback listener;
  bool closed = false,
      completionHandled = false,
      opened = false,
      positionWasSet = false,
      initializing = true,
      nativeClosed = false,
      failurePaused = false,
      playRequested = false;
  bool subtitleSearchStarted = false, restoringTracks = false;
  Object? restoredTracks;
  Future<void>? automaticSubtitleLoad;
  bool aheadAttempted = false;
  int errorRevision = 0;
  final metadataReady = Completer<void>();
  final subtitleGate = AsyncGate();
  final audioGate = AsyncGate();
  VideoGeometry? geometry;
  PlayerState? castBookmark;
  PlayerState? pipBookmark;
  Future<void>? closing, retirementPause, retirementSave;
  Future<void>? pipRestoring;
  Timer? recoveryTimer;
  Duration recoveryPosition = Duration.zero;
  int healthyRecoveryChecks = 0;
}

class _PreparedSource {
  _PreparedSource(this.entry);
  final PlaybackEntry entry;
  final scope = RequestScope();
  DownloadSpec? source;
  DateTime? readyAt;
  Timer? expiry;
  bool cancelled = false;
}

class PlaybackController extends ChangeNotifier {
  PlaybackController({
    required List<PlaybackEntry> entries,
    required this.initialIndex,
    required this.history,
    required this.prepare,
    required this.release,
    required this.retain,
    required this.backendFactory,
    this.initializePlayback,
    this.checkSource,
    this.checkDownload,
    this.refresh,
    this.prepareDownload,
    this.subtitlesFor,
    this.readSubtitle,
    this.prepareAhead,
    this.checkAhead,
    this.sourceAccepted,
    this.externalStreamFactory = ExternalPlaybackStream.new,
    this.castSessionFactory = _managedCastSession,
    CastPlatform? castPlatform,
    DateTime Function()? now,
  }) : entries = List.unmodifiable(entries),
       castPlatform = castPlatform ?? CastPlatform(),
       preferences = history.preferences,
       index = initialIndex {
    require(
      entries.isNotEmpty && initialIndex >= 0 && initialIndex < entries.length,
      '播放列表为空',
    );
    sourceProgress.addListener(_changed);
    _playlistFolder = playbackFolder(current);
    playlistOrder = history.orderFor(_playlistFolder);
    _orderPlaylist();
    preferences = history.preferencesFor(folderKey);
    _persistedPreferences = preferences;
    sleepTimer = PlaybackSleepTimer(onExpired: _stopForSleep, now: now)
      ..addListener(_onSleepChanged);
  }
  final List<PlaybackEntry> entries;
  final int initialIndex;
  final PlaybackStore history;
  final PreparePlayback prepare;
  final PreparePlayback? refresh;
  final PreparePlayback? prepareDownload;
  final PreparePlayback? prepareAhead;
  final VoidCallback? checkAhead;
  final void Function(PlaybackEntry entry)? sourceAccepted;
  _PreparedSource? _prepared;
  final _aheadTasks = <Future<void>>{};
  final List<PlaybackSubtitle> Function(PlaybackEntry entry)? subtitlesFor;
  final Future<File> Function(
    PlaybackEntry entry,
    PlaybackSubtitle subtitle,
    RequestScope scope,
  )?
  readSubtitle;
  List<PlaybackSubtitle> get availableSubtitles => sortSubtitles(current.name, {
    ...(subtitlesFor?.call(current) ?? const []),
  });
  String? get cloudSubtitleId => _selection?.cloudSubtitleId;
  bool subtitleLoading = false;
  RequestScope? _subtitleScope;
  final _subtitleLoads = <Future<void>>{};
  final Future<void> Function(DownloadSpec source) release;
  final void Function(DownloadSpec source) retain;
  final PlaybackBackend Function(PlaybackEntry entry, bool hardwareAcceleration)
  backendFactory;
  final Future<void> Function()? initializePlayback;
  final ExternalPlaybackStream Function(DownloadSpec source)
  externalStreamFactory;
  final CastSession Function(CastDevice device, DownloadSpec source)
  castSessionFactory;
  final CastPlatform castPlatform;
  CastSession? _cast;
  CastDevice? _castTarget;
  bool _castPlatformUsed = false;
  bool _castSourceRefreshAttempted = false;
  Future<void>? _castClosing;
  DownloadSpec? _castSource;
  RequestScope? _castScope;
  int _castRevision = 0;
  bool connectingCast = false;
  final _castTasks = <Future<void>>{};
  Future<void>? _castDisconnecting;
  bool get disconnectingCast => _castDisconnecting != null;
  CastSession? get castSession => _cast;
  bool get casting => _cast != null;
  final VoidCallback? checkSource;
  final VoidCallback? checkDownload;
  final sourceProgress = OperationProgress();

  /// The page can finish its native orientation/layout transition before play.
  Future<void> Function()? beforePlay;
  Future<double> Function(double)? systemVolumeControl;
  double? _systemVolume;
  PlaybackPreferences preferences;
  late PlaybackPreferences _persistedPreferences;
  late final String? _playlistFolder;
  late PlaybackPlaylistOrder playlistOrder;
  late List<int> playlistIndices, _playlistPositions;
  late final PlaybackSleepTimer sleepTimer;
  PlaybackSleepMode _sleepMode = PlaybackSleepMode.off;
  int _sleepRevision = 0;
  String? get folderKey => playbackFolder(current);
  // Android MediaStore and opaque document URIs do not expose a directory.
  // Keep their local brightness without inventing a shared folder identity
  // for playlist order, subtitles or cloud account preferences.
  String? get brightnessKey =>
      folderKey ??
      (current.source?.kind == PlaybackSourceKind.local
          ? playbackKey(['local-brightness-v1'])
          : null);
  bool get remembersFolder => history.remembersFolder(folderKey);
  int index, _generation = 0;
  bool loading = false, closed = false, boosting = false, _background = false;
  bool _visible = true;
  bool backgroundPlaybackReady = false;
  bool get backgroundPlaybackEnabled =>
      preferences.backgroundPlayback && backgroundPlaybackReady;
  bool get wantsPlayback => _playWhenReady && !sleepTimer.stopped && !closed;
  bool get _canPlayInBackground => !_background || backgroundPlaybackEnabled;
  bool boostLocked = false;
  double? _temporaryBoostRate;
  Future<void>? _boostRateSync;
  bool _sourceRecoveryUsed = false;
  final _decoderRecovery = PlaybackDecoderRecovery();
  bool _playWhenReady = true;
  String error = '', notice = '';
  bool playbackRuntimeFailed = false;
  Object? sourceError;
  double get subtitleDelay => _selection?.subtitleDelay ?? 0;
  double get audioDelay => _selection?.audioDelay ?? 0;
  PlaybackSelection? _selection;
  Json _playlistTracks = {};
  Duration resumedFrom = Duration.zero;
  _Session? _session;
  RequestScope? _scope;
  Timer? _saveTimer;
  Future<void>? _closeFuture;
  final _inflightLoads = <Future<void>>{};
  final _preferenceGate = AsyncGate();
  ExternalPlaybackStream? _externalStream;
  DownloadSpec? _externalSource;
  RequestScope? _externalScope;
  int _externalRevision = 0;
  bool openingExternalPlayer = false;
  bool get playingExternally => _externalStream != null;
  _SystemPipSession? _pipSession;
  RequestScope? _pipScope;
  int _pipRevision = 0;
  bool preparingSystemPip = false;
  Future<void>? _pipClosing;
  SystemPipPlayback? get systemPipPlayback => _pipSession?.playback;
  bool get usingSystemPip => _pipSession != null;
  PlaybackEntry get current => entries[index];
  PlaybackBackend? get backend => _session?.backend;
  PlayerState get state {
    final cast = _cast;
    if (cast != null) return cast.state;
    final value =
        _pipSession?.state ??
        _session?.pipBookmark ??
        backend?.state ??
        const PlayerState();
    return systemVolumeControl != null && _systemVolume != null
        ? value.copyWith(volume: _systemVolume)
        : value;
  }

  int get playlistPosition => _playlistPositions[index];
  int playlistPositionOf(int entryIndex) => _playlistPositions[entryIndex];
  int? get previousIndex =>
      canPrevious ? playlistIndices[playlistPosition - 1] : null;
  int? get nextIndex => canNext ? playlistIndices[playlistPosition + 1] : null;
  bool get canPrevious => playlistPosition > 0;
  bool get canNext => playlistPosition + 1 < entries.length;
  bool get ready =>
      !loading &&
      !connectingCast &&
      !disconnectingCast &&
      (casting
          ? _cast!.connected && !_cast!.connectionLost
          : error.isEmpty && backend != null);
  bool get hasVideo => current.video;
  int get connections => preferences.connectionsFor(current.platform);
  bool get usingSoftwareDecoder =>
      hasVideo &&
      (backend?.hardwareDecodingActive == false ||
          _session?.hardwareAcceleration == false);
  VideoGeometry? get videoGeometry => hasVideo
      ? _session?.geometry ?? history.videoGeometry(current.key)
      : null;
  double get effectiveRate => boosting
      ? (_temporaryBoostRate ?? preferences.boostRate)
      : preferences.rate;
  int get generation => _generation;
  bool canResumeAfterPanel(int generation, int stopRevision) =>
      ready &&
      !closed &&
      !_background &&
      generation == _generation &&
      !sleepTimer.stopped &&
      sleepTimer.stopRevision == stopRevision;

  Future<Uint8List> screenshot({bool includeSubtitles = false}) async {
    final session = _session;
    require(
      ready && hasVideo && session?.backend.supportsScreenshot == true,
      '请等待视频画面加载完成后截图',
    );
    final bytes = await session!.backend.screenshot(
      includeSubtitles: includeSubtitles,
    );
    require(_current(session), '视频已切换，请重新截图');
    require(
      bytes != null && bytes.isNotEmpty && bytes.length <= 32 * 1024 * 1024,
      '无法获取当前画面，视频分辨率过大或画面尚未就绪',
    );
    return bytes!;
  }

  void _changed() {
    if (!closed) notifyListeners();
  }

  void _orderPlaylist() {
    playlistIndices = orderedPlaybackIndices(entries, playlistOrder);
    _playlistPositions = List.filled(entries.length, 0);
    for (var i = 0; i < playlistIndices.length; i++) {
      _playlistPositions[playlistIndices[i]] = i;
    }
  }

  Future<void> setPlaylistOrder(PlaybackPlaylistOrder order) async {
    if (closed || loading || playlistOrder == order) return;
    playlistOrder = order;
    _orderPlaylist();
    _discardPrepared();
    _session?.aheadAttempted = false;
    _changed();
    await _preferenceGate.run(() => history.saveOrder(_playlistFolder, order));
  }

  Future<void> setRememberFolder(bool enabled) async {
    final key = folderKey, generation = _generation;
    if (key == null || loading || closed) return;
    await _preferenceGate.run(() => history.rememberFolder(key, enabled));
    if (closed || generation != _generation) return;
    final wasSubtitles = preferences.subtitles;
    preferences = history.preferencesFor(key);
    _persistedPreferences = preferences;
    _changed();
    await _command((backend) async {
      await backend.setRate(effectiveRate);
      if (generation != _generation) return;
      if (wasSubtitles != preferences.subtitles) {
        await backend.setSubtitleTrack(
          preferences.subtitles
              ? (_selection?.subtitle?.id == 'no'
                    ? SubtitleTrack.auto()
                    : _selection?.subtitle ?? SubtitleTrack.auto())
              : SubtitleTrack.no(),
        );
      }
    });
  }

  void _onSleepChanged() {
    if (closed ||
        (_sleepMode == sleepTimer.mode &&
            _sleepRevision == sleepTimer.stopRevision)) {
      return;
    }
    _sleepMode = sleepTimer.mode;
    _sleepRevision = sleepTimer.stopRevision;
    _discardPrepared();
    _session?.aheadAttempted = false;
    _changed();
    if (sleepTimer.mode == PlaybackSleepMode.episode &&
        ready &&
        state.completed) {
      unawaited(sleepTimer.finishEpisode());
    }
  }

  Future<void> _stopForSleep() async {
    if (closed) return;
    notice = '定时停止已生效，播放进度已保留';
    if (casting || connectingCast || _castTarget != null) {
      await disconnectCast();
      _changed();
      return;
    }
    await pause();
    // A timer can expire while the native play command is still completing.
    // The opening path also checks _playWhenReady after that command returns.
    if (!closed && sleepTimer.stopped && state.playing) {
      try {
        await backend?.pause();
      } catch (_) {}
    }
    _changed();
  }

  Map<String, Object?> _logFields(
    PlaybackEntry entry,
    String stage, {
    _Session? session,
    PlaybackFailure? failure,
  }) => {
    'playback': DiagnosticLog.reference(entry.key),
    'generation': _generation,
    'platform': entry.platform?.key,
    'sourceKind':
        entry.source?.kind.name ??
        (entry.platform == null ? 'unknown' : 'cloud'),
    'video': entry.video,
    'stage': stage,
    'decoder':
        (session?.hardwareAcceleration ?? preferences.hardwareAcceleration)
        ? 'hardware'
        : 'software',
    'connections': preferences.connectionsFor(entry.platform),
    'segmentSizeMiB': preferences.segmentSizeMiB,
    'positionMs': session?.backend.state.position.inMilliseconds ?? 0,
    'durationMs': session?.backend.state.duration.inMilliseconds ?? 0,
    'resumeMs': resumedFrom.inMilliseconds,
    'sourceRecoveryUsed': _sourceRecoveryUsed,
    if (session != null) ...session.backend.diagnosticFields,
    if (failure != null) ...{
      'kind': failure.kind.name,
      'status': ?failure.status,
    },
  };

  Future<void> start() => load(initialIndex);
  Future<void> load(
    int next, {
    bool fromStart = false,
    Duration? startPosition,
    bool? playWhenReady,
    bool refreshSource = false,
    bool automaticRecovery = false,
    bool automaticAdvance = false,
  }) {
    if (closed || next < 0 || next >= entries.length) return Future.value();
    if (!automaticRecovery && !automaticAdvance && playWhenReady != false) {
      sleepTimer.acknowledgePlay();
    }
    final future = _load(
      next,
      fromStart: fromStart,
      startPosition: startPosition,
      playWhenReady: playWhenReady,
      refreshSource: refreshSource,
      automaticRecovery: automaticRecovery,
    );
    return _trackLoad(future);
  }

  Future<void> _trackLoad(Future<void> future) {
    _inflightLoads.add(future);
    unawaited(
      future.then<void>(
        (_) => _inflightLoads.remove(future),
        onError: (Object _, StackTrace _) {
          _inflightLoads.remove(future);
        },
      ),
    );
    return future;
  }

  Future<void> _load(
    int next, {
    required bool fromStart,
    Duration? startPosition,
    bool? playWhenReady,
    required bool refreshSource,
    required bool automaticRecovery,
    bool decoderRecovery = false,
  }) async {
    final continueCast = _castTarget ?? _cast?.device;
    if (_cast != null) _session?.castBookmark = _cast!.bookmarkState;
    _castSourceRefreshAttempted = false;
    final loadWatch = Stopwatch()..start();
    DiagnosticLog.event(
      'player.load',
      fields: {
        'index': next,
        'fromStart': fromStart,
        'refresh': refreshSource,
        'automaticRecovery': automaticRecovery,
        'platform': entries[next].platform?.key,
        'playback': DiagnosticLog.reference(entries[next].key),
        'generation': _generation + 1,
      },
    );
    final generation = ++_generation, old = _session;
    // Acquire before retiring the old reader, which may own a temporary file.
    DownloadSpec? unowned;
    if (decoderRecovery && old != null) {
      retain(old.source);
      unowned = old.source;
    }
    _externalRevision++;
    _externalScope?.cancel();
    _pipRevision++;
    _pipScope?.cancel();
    if (_pipSession != null) old?.pipBookmark = _pipSession!.state;
    final retiredSelection = _selection?.key == entries[next].key
        ? null
        : _selection;
    if (_selection?.key != entries[next].key) {
      final nextFolder = playbackFolder(entries[next]);
      _selection = PlaybackSelection(entries[next].key)
        ..restoreRemembered(
          nextFolder == null
              ? _playlistTracks
              : history.trackSelectionFor(nextFolder),
        );
    }
    final selection = _selection!;
    sourceProgress.clear();
    if (!automaticRecovery) {
      _sourceRecoveryUsed = false;
      _decoderRecovery.reset();
    }
    _playWhenReady = (playWhenReady ?? true) && !sleepTimer.stopped;
    _scope?.cancel();
    _subtitleScope?.cancel();
    subtitleLoading = false;
    final scope = _scope = RequestScope();
    _saveTimer?.cancel();
    _session = null;
    unawaited(_pauseForRetirement(old));
    index = next;
    loading = true;
    error = '';
    playbackRuntimeFailed = false;
    sourceError = null;
    notice = decoderRecovery
        ? (_decoderRecovery.hardwareOverride == false
              ? '正在切换软件解码并恢复进度'
              : '正在重新初始化画面并恢复进度')
        : automaticRecovery
        ? '视频连接中断，正在刷新地址并恢复进度'
        : '';
    boosting = false;
    boostLocked = false;
    _temporaryBoostRate = null;
    resumedFrom = Duration.zero;
    _changed();
    PlaybackBackend? warming;
    Future<void>? warmingReady;
    var stage = 'retire';
    var sourceMs = 0;
    final stageTimes = <String, int>{};
    var stageStart = loadWatch.elapsedMilliseconds;
    void finishStage(String name) {
      final now = loadWatch.elapsedMilliseconds;
      stageTimes[name] = (stageTimes[name] ?? 0) + now - stageStart;
      stageStart = now;
    }

    try {
      await _stopSystemPip();
      await _stopExternalPlayback();
      await _stopCast(keepPlatform: continueCast != null);
      await _retire(old);
      _independentBookmark = null;
      await retiredSelection?.release();
      await _preferenceGate.run(() async {});
      finishStage('retireMs');
      if (closed || generation != _generation) return;
      if (decoderRecovery) {
        require(old?.nativeClosed == true, '播放器关闭未完成，请退出播放页后重试');
      }
      preferences = history.preferencesFor(folderKey);
      _persistedPreferences = preferences;
      _changed();
      checkSource?.call();
      if (initializePlayback case final initialize?) {
        stage = 'runtime';
        // Leaving the page cancels this waiter, not the shared library load.
        // Other playback requests may still need that same initialization.
        await scope.run(
          () => RequestScope.cancellable(Future<void>.sync(initialize)),
        );
        finishStage('runtimeInitMs');
        if (closed || generation != _generation) return;
        checkSource?.call();
      }
      stage = 'backend_create';
      final requestedHardware = automaticRecovery
          ? _decoderRecovery.hardwareOverride ??
                preferences.hardwareAcceleration
          : preferences.hardwareAcceleration;
      warming = backendFactory(current, requestedHardware);
      warmingReady = warming.initialize();
      unawaited(warmingReady.catchError((Object _) {}));
      stage = 'source';
      final sourceWatch = Stopwatch()..start();
      unowned ??= refreshSource ? null : _takePrepared(current);
      _discardPrepared();
      if (unowned != null && !decoderRecovery) checkAhead?.call();
      unowned ??= await sourceProgress.run<DownloadSpec>(
        () => (refreshSource ? refresh ?? prepare : prepare)(current, scope),
      );
      sourceMs = sourceWatch.elapsedMilliseconds;
      finishStage('sourceStageMs');
      checkSource?.call();
      if (closed || generation != _generation) return;
      final source = unowned, entry = current;
      sourceAccepted?.call(entry);
      final bookmark = history.bookmark(entry.key);
      final start =
          startPosition ??
          (fromStart || !preferences.resume
              ? Duration.zero
              : bookmark?.resumePosition ?? Duration.zero);
      resumedFrom = start;
      var hardware = requestedHardware;
      for (var attempt = 0; attempt < 2; attempt++) {
        stage = 'backend_create';
        final backend = warming ?? backendFactory(entry, hardware);
        final initialized = warmingReady;
        warming = null;
        warmingReady = null;
        final session = _Session(entry, source, backend, hardware, selection);
        unowned = null;
        _session = session;
        session.listener = () => _onState(session);
        backend.addListener(session.listener);
        _changed();
        try {
          stage = 'backend_open';
          await (initialized ?? backend.initialize());
          finishStage('backendInitWaitMs');
          if (!_current(session)) return;
          await backend.setConnections(connections);
          if (!_current(session)) return;
          await backend.setSegmentSizeMiB(preferences.segmentSizeMiB);
          if (!_current(session)) return;
          await backend.setDecoderCompatibility(
            preferences.decoderCompatibility,
          );
          if (!_current(session)) return;
          backend.setAutomaticRenderQuality(preferences.automaticRenderQuality);
          await backend.open(source, start);
          finishStage('backendOpenMs');
          if (!_current(session)) return;
          session.opened = true;
          _rememberGeometry(session);
          if (entry.video &&
              session.geometry == null &&
              session.errorRevision == 0) {
            await session.metadataReady.future.timeout(
              const Duration(seconds: 3),
              onTimeout: () {},
            );
          }
          if (!_current(session)) return;
          _checkInitialization(session);
          stage = 'configure';
          finishStage('metadataWaitMs');
          await backend.setRate(preferences.rate);
          if (!_current(session)) return;
          // Android uses the media stream volume; do not attenuate it again.
          await backend.setVolume(
            systemVolumeControl == null ? preferences.volume : 100,
          );
          if (!_current(session)) return;
          if (!preferences.subtitles) {
            await backend.setSubtitleTrack(SubtitleTrack.no());
          }
          if (!_current(session)) return;
          await _restoreSelection(session);
          if (!_current(session)) return;
          final duration = backend.state.duration;
          if (duration > Duration.zero && start >= duration) {
            resumedFrom = Duration.zero;
            await backend.seek(Duration.zero);
          } else if (!fromStart &&
              startPosition == null &&
              preferences.skipIntroSeconds > 0 &&
              start.inSeconds < preferences.skipIntroSeconds &&
              duration.inSeconds >
                  preferences.skipIntroSeconds +
                      preferences.skipOutroSeconds +
                      5) {
            await backend.seek(Duration(seconds: preferences.skipIntroSeconds));
          }
          if (!_current(session)) return;
          _checkInitialization(session);
          stage = 'presentation';
          finishStage('configureMs');
          await beforePlay?.call();
          finishStage('presentationMs');
          if (!_current(session)) return;
          stage = 'play';
          sleepTimer.checkDeadline();
          session.playRequested = _playWhenReady && !sleepTimer.stopped;
          if (_castTarget == null &&
              _canPlayInBackground &&
              session.playRequested) {
            await backend.play();
          }
          if (!_current(session)) return;
          if (!_playWhenReady || sleepTimer.stopped) await backend.pause();
          if (!_current(session)) return;
          _checkInitialization(session);
          session.initializing = false;
          loading = false;
          finishStage('playCommandMs');
          DiagnosticLog.event(
            'player.ready',
            fields: {
              ..._logFields(entry, 'ready', session: session),
              'automaticRecovery': automaticRecovery,
              'sourceMs': sourceMs,
              'loadElapsedMs': loadWatch.elapsedMilliseconds,
              ...stageTimes,
            },
          );
          try {
            await history.opened(entry.key, entry.name, entry.source);
          } catch (_) {
            notice = '播放记录未能保存，请检查存储空间';
          }
          if (!_current(session)) return;
          _saveTimer = Timer.periodic(
            const Duration(seconds: 10),
            (_) => unawaited(saveProgress()),
          );
          _onState(session);
          _autoSubtitle(session);
          if (continueCast != null) {
            // An earlier handoff can still be resolving a refreshed source.
            // Join its cancelled task before claiming the next TV session.
            await _settleCastTasks();
            if (identical(_castTarget, continueCast) &&
                _current(session) &&
                !sleepTimer.stopped) {
              try {
                await castTo(continueCast, playWhenReady: _playWhenReady);
              } catch (e) {
                if (_current(session)) {
                  notice = e is AppException ? e.message : '下一集投屏失败，请重新连接电视';
                  _changed();
                }
              }
            }
          }
          return;
        } catch (e, stack) {
          if (!_current(session)) return;
          if (!entry.video ||
              !hardware ||
              decoderRecovery ||
              attempt != 0 ||
              !backend.canRetryWithSoftware ||
              e is TimeoutException ||
              !{'backend_open', 'play'}.contains(stage) ||
              !_allowsSoftwareFallback(backend)) {
            rethrow;
          }
          DiagnosticLog.error(
            'player.hardware_fallback',
            e,
            stack,
            fields: {
              ..._logFields(
                entry,
                stage,
                session: session,
                failure: backend.failure,
              ),
              'recovery': 'software',
            },
          );
          // Keep the source lease across reconstruction. No second share
          // transfer, expired-link refresh or premature temporary-file delete.
          retain(source);
          unowned = source;
          _session = null;
          await _retire(session);
          finishStage('fallbackRetireMs');
          if (closed || generation != _generation) return;
          require(session.nativeClosed, '播放器初始化未完成，请退出播放页后重试');
          hardware = false;
          error = '';
          notice = '硬件解码初始化失败，已切换软件解码重试';
          _changed();
        }
      }
    } catch (e, stack) {
      if (!closed && generation == _generation) {
        final failure =
            _session?.backend.failure ?? (e is PlaybackFailure ? e : null);
        DiagnosticLog.error(
          'player.load_failed',
          e,
          stack,
          fields: {
            ..._logFields(
              entries[next],
              stage,
              session: _session,
              failure: failure,
            ),
            'recovery': _canRefresh(failure) ? 'refresh' : 'none',
            ...stageTimes,
            'failedStageElapsedMs': loadWatch.elapsedMilliseconds - stageStart,
          },
        );
        if (decoderRecovery || failure?.decoderUnavailable == true) {
          final failed = _session;
          if (failed != null && _scheduleDecoderRecovery(failed)) return;
        }
        if (_canRefresh(failure)) {
          _sourceRecoveryUsed = true;
          await load(
            index,
            startPosition: _retryPosition(),
            playWhenReady: _playWhenReady,
            refreshSource: true,
            automaticRecovery: true,
          );
          return;
        }
        error = e is AppException ? e.message : '播放加载失败，请刷新链接重试，或下载后打开';
        playbackRuntimeFailed = e is PlaybackRuntimeUnavailable;
        sourceError = stage == 'source' ? e : null;
        loading = false;
        final failed = _session;
        if (failed != null) _pauseFailure(failed);
        _changed();
      }
    } finally {
      if (warming != null) {
        try {
          await warming.close();
        } catch (e, stack) {
          DiagnosticLog.error('player.prepared_backend_close', e, stack);
        }
      }
      if (unowned != null) await _releaseSafely(unowned);
      if (generation == _generation &&
          error.isNotEmpty &&
          !casting &&
          !connectingCast) {
        _castTarget = null;
        await _releaseCastPlatform();
      }
    }
  }

  void _trackAhead(Future<void> task) {
    _aheadTasks.add(task);
    unawaited(
      task.then<void>(
        (_) => _aheadTasks.remove(task),
        onError: (Object _, StackTrace _) => _aheadTasks.remove(task),
      ),
    );
  }

  void _discardPrepared() {
    final prepared = _prepared;
    _prepared = null;
    if (prepared == null) return;
    prepared.expiry?.cancel();
    prepared.cancelled = true;
    prepared.scope.cancel();
    final source = prepared.source;
    prepared.source = null;
    if (source != null) _trackAhead(_releaseSafely(source));
  }

  DownloadSpec? _takePrepared(PlaybackEntry entry) {
    final prepared = _prepared;
    if (prepared == null ||
        prepared.cancelled ||
        prepared.entry.key != entry.key ||
        prepared.source == null ||
        prepared.readyAt == null ||
        DateTime.now().difference(prepared.readyAt!) >
            const Duration(seconds: 45)) {
      return null;
    }
    _prepared = null;
    prepared.expiry?.cancel();
    final source = prepared.source;
    prepared.source = null;
    return source;
  }

  void _maybePrepareNext(_Session session) {
    final state = session.backend.state;
    if (prepareAhead == null ||
        session.aheadAttempted ||
        !ready ||
        !_current(session) ||
        !preferences.autoNext ||
        sleepTimer.mode == PlaybackSleepMode.episode ||
        sleepTimer.stopped ||
        !canNext ||
        !_playWhenReady ||
        !session.playRequested ||
        _background ||
        !state.playing ||
        state.buffering ||
        state.duration < const Duration(minutes: 2)) {
      return;
    }
    final remaining =
        state.duration -
        state.position -
        Duration(seconds: preferences.skipOutroSeconds);
    if (remaining <= Duration.zero || remaining > const Duration(seconds: 30)) {
      return;
    }
    session.aheadAttempted = true;
    _discardPrepared();
    final prepared = _prepared = _PreparedSource(entries[nextIndex!]);
    _trackAhead(_prepareNext(prepared));
  }

  Future<void> _prepareNext(_PreparedSource prepared) async {
    final deadline = Timer(const Duration(seconds: 20), () {
      prepared.cancelled = true;
      prepared.scope.cancel();
    });
    DownloadSpec? unowned;
    try {
      checkSource?.call();
      checkAhead?.call();
      unowned = await prepareAhead!(prepared.entry, prepared.scope);
      checkSource?.call();
      checkAhead?.call();
      if (closed || prepared.cancelled || !identical(prepared, _prepared)) {
        return;
      }
      prepared.source = unowned;
      prepared.readyAt = DateTime.now();
      prepared.expiry = Timer(const Duration(seconds: 45), () {
        if (identical(prepared, _prepared)) _discardPrepared();
      });
      unowned = null;
      DiagnosticLog.event(
        'player.next_source_ready',
        fields: {
          'platform': prepared.entry.platform?.key,
          'playback': DiagnosticLog.reference(prepared.entry.key),
        },
      );
    } catch (e, stack) {
      if (!closed && !prepared.cancelled) {
        DiagnosticLog.error(
          'player.next_source_failed',
          e,
          stack,
          fields: {'platform': prepared.entry.platform?.key},
        );
      }
    } finally {
      deadline.cancel();
      if (unowned != null) await _releaseSafely(unowned);
      if (identical(prepared, _prepared) && prepared.source == null) {
        _prepared = null;
      }
    }
  }

  void _checkInitialization(_Session session) {
    if (session.errorRevision != 0) {
      throw session.backend.failure ?? const AppException('播放器初始化失败');
    }
  }

  Future<void> _restoreSelection(_Session session) async {
    if (session.restoringTracks) return;
    session.restoringTracks = true;
    session.restoredTracks = session.backend.state.tracks;
    final selection = session.selection, backend = session.backend;
    final audio = selection.audioFor(backend.state.tracks);
    final subtitle = selection.subtitleFor(backend.state.tracks);
    final audioRevision = selection.audioRevision;
    final subtitleRevision = selection.subtitleRevision;
    try {
      if (audio != null) {
        await session.audioGate.run(() async {
          if (!_current(session) || audioRevision != selection.audioRevision) {
            return;
          }
          await backend.setAudioTrack(audio);
        });
      }
      if (!_current(session)) return;
      if (preferences.subtitles && subtitle != null) {
        await session.subtitleGate.run(() async {
          if (!_current(session) ||
              subtitleRevision != selection.subtitleRevision) {
            return;
          }
          await backend.setSubtitleTrack(subtitle);
        });
      }
      if (!_current(session)) return;
      if (selection.audioDelay != 0) {
        await backend.setAudioDelay(selection.audioDelay);
      }
      if (!_current(session)) return;
      if (selection.subtitleDelay != 0) {
        await backend.setSubtitleDelay(selection.subtitleDelay);
      }
    } catch (e, stack) {
      if (!_current(session)) return;
      notice = '部分音轨或字幕设置未能恢复，可在播放设置中重新选择';
      DiagnosticLog.error(
        'player.selection_restore_failed',
        e,
        stack,
        fields: _logFields(
          session.entry,
          'restore_selection',
          session: session,
        ),
      );
    } finally {
      session.restoringTracks = false;
      if (_current(session) &&
          !session.initializing &&
          !identical(session.restoredTracks, backend.state.tracks)) {
        unawaited(_restoreSelection(session));
      }
    }
  }

  void _autoSubtitle(_Session session) {
    if (readSubtitle == null ||
        session.subtitleSearchStarted ||
        !preferences.subtitles ||
        session.selection.subtitleRevision > 0 ||
        session.selection.subtitle != null ||
        !_current(session)) {
      return;
    }
    session.subtitleSearchStarted = true;
    final candidate = matchingSubtitle(session.entry.name, availableSubtitles);
    if (candidate != null) {
      final task = loadCloudSubtitle(candidate, automatic: true);
      session.automaticSubtitleLoad = task;
      unawaited(task);
    }
  }

  Future<void> loadCloudSubtitle(
    PlaybackSubtitle subtitle, {
    bool automatic = false,
  }) {
    final future = _loadCloudSubtitle(subtitle, automatic: automatic);
    _subtitleLoads.add(future);
    unawaited(
      future.then<void>(
        (_) => _subtitleLoads.remove(future),
        onError: (Object _, StackTrace _) => _subtitleLoads.remove(future),
      ),
    );
    return future;
  }

  Future<void> _loadCloudSubtitle(
    PlaybackSubtitle subtitle, {
    required bool automatic,
  }) async {
    final session = _session, reader = readSubtitle;
    if (session == null ||
        !ready ||
        reader == null ||
        !availableSubtitles.any((item) => item.id == subtitle.id)) {
      return;
    }
    _subtitleScope?.cancel();
    final scope = _subtitleScope = RequestScope();
    final expected = _generation, revision = session.selection.subtitleRevision;
    subtitleLoading = true;
    if (!automatic) notice = '';
    _changed();
    File? file;
    try {
      file = await reader(session.entry, subtitle, scope);
      checkSource?.call();
      if (!_current(session) ||
          scope.token.isCancelled ||
          revision != session.selection.subtitleRevision ||
          automatic && !preferences.subtitles) {
        return;
      }
      final staged = file;
      file = null;
      await _attachSubtitle(
        staged,
        subtitle.name,
        expected,
        cloudSubtitleId: subtitle.id,
        scope: scope,
      );
      if (!automatic &&
          _current(session) &&
          !scope.token.isCancelled &&
          session.selection.cloudSubtitleId == subtitle.id) {
        notice = '已加载字幕：${subtitle.name}';
      }
    } catch (e, stack) {
      if (_current(session) && !scope.token.isCancelled) {
        DiagnosticLog.error(
          'player.subtitle_load_failed',
          e,
          stack,
          fields: _logFields(session.entry, 'subtitle', session: session),
        );
        if (!automatic) {
          notice = e is AppException ? '字幕加载失败：${e.message}' : '字幕加载失败，请重新选择字幕';
        }
      }
    } finally {
      if (file != null) await _deleteSubtitleFile(file);
      if (identical(scope, _subtitleScope)) {
        subtitleLoading = false;
        _changed();
      }
    }
  }

  bool _canRefresh(PlaybackFailure? failure) =>
      !closed &&
      refresh != null &&
      !_sourceRecoveryUsed &&
      failure?.refreshable == true;

  bool _scheduleDecoderRecovery(_Session session) {
    if (!_current(session) ||
        !session.entry.video ||
        session.failurePaused ||
        _background ||
        casting ||
        connectingCast ||
        usingSystemPip ||
        openingExternalPlayer ||
        session.backend.failure?.decoderUnavailable == true ||
        session.backend.failure?.kind != PlaybackFailureKind.decoder) {
      return false;
    }
    final (width, height, fps) = _decoderWorkload(session.backend);
    final hardware = _decoderRecovery.next(
      hardware: session.hardwareAcceleration,
      width: width,
      height: height,
      fps: fps,
      rate: effectiveRate,
    );
    if (hardware == null) return false;
    final expected = _generation, position = _retryPosition();
    loading = true;
    notice = hardware ? '画面播放异常，正在恢复' : '正在切换软件解码并恢复进度';
    DiagnosticLog.event(
      'player.decoder_recovery',
      fields: {
        ..._logFields(session.entry, 'decoder_recovery', session: session),
        'attempt': _decoderRecovery.attempts,
        'hardware': hardware,
      },
    );
    _pauseFailure(session);
    scheduleMicrotask(() {
      if (!_current(session) || expected != _generation) return;
      unawaited(
        _trackLoad(
          _load(
            index,
            fromStart: false,
            startPosition: position,
            playWhenReady: _playWhenReady,
            refreshSource: false,
            automaticRecovery: true,
            decoderRecovery: true,
          ),
        ),
      );
    });
    return true;
  }

  (int?, int?, double?) _decoderWorkload(PlaybackBackend backend) {
    final state = backend.state;
    final selected = state.tracks.video.where(
      (t) =>
          !{'auto', 'no'}.contains(t.id) &&
          t.albumart != true &&
          t.image != true,
    );
    final track =
        selected.where((t) => t.id == state.track.video.id).firstOrNull ??
        (state.track.video.id == 'auto' ? selected.firstOrNull : null);
    final fps = backend.diagnosticFields['videoFps'];
    return (
      track?.w ?? state.width,
      track?.h ?? state.height,
      track?.fps ?? (fps is num ? fps.toDouble() : null),
    );
  }

  bool _allowsSoftwareFallback(PlaybackBackend backend) {
    final (width, height, fps) = _decoderWorkload(backend);
    return PlaybackDecoderRecovery.allowsSoftware(
      width: width,
      height: height,
      fps: fps,
      rate: preferences.rate,
    );
  }

  Duration _retryPosition() {
    if (state.position > Duration.zero || _session?.positionWasSet == true) {
      return state.position;
    }
    return resumedFrom > Duration.zero
        ? resumedFrom
        : history.bookmark(current.key)?.resumePosition ?? Duration.zero;
  }

  void _pauseFailure(_Session session) {
    if (!_current(session) || session.failurePaused) return;
    session.failurePaused = true;
    // Stop playback and new proxy requests even when initialization failed
    // after play() began. A second error from pause cannot start a retry loop.
    unawaited(session.backend.pause().catchError((Object _) {}));
  }

  bool _current(_Session session) =>
      !closed && identical(session, _session) && !session.closed;

  void _stopRecoveryWatch(_Session session) {
    session.recoveryTimer?.cancel();
    session.recoveryTimer = null;
    session.healthyRecoveryChecks = 0;
  }

  void _watchRecovery(_Session session) {
    final state = session.backend.state;
    if (!_sourceRecoveryUsed ||
        session.initializing ||
        loading ||
        error.isNotEmpty ||
        session.failurePaused ||
        _background ||
        !session.playRequested ||
        !state.playing ||
        state.buffering ||
        state.completed) {
      _stopRecoveryWatch(session);
      return;
    }
    if (session.recoveryTimer != null) return;
    session.recoveryPosition = state.position;
    const interval = Duration(seconds: 5);
    session.recoveryTimer = Timer.periodic(interval, (_) {
      if (!_current(session)) {
        _stopRecoveryWatch(session);
        return;
      }
      final state = session.backend.state;
      final progress = state.position - session.recoveryPosition;
      session.recoveryPosition = state.position;
      final largestStep =
          Duration(
            microseconds: (interval.inMicroseconds * effectiveRate).ceil(),
          ) +
          const Duration(seconds: 2);
      session.healthyRecoveryChecks =
          state.playing &&
              !state.buffering &&
              progress > Duration.zero &&
              progress <= largestStep
          ? session.healthyRecoveryChecks + 1
          : 0;
      if (session.healthyRecoveryChecks >= 6) {
        // Rearm after 30 seconds of actual playback, not elapsed pause time or
        // a seek jump. Consecutive failed reconnects still stop after one try.
        _sourceRecoveryUsed = false;
        _stopRecoveryWatch(session);
        DiagnosticLog.event(
          'player.recovery_rearmed',
          fields: _logFields(
            session.entry,
            'healthy_playback',
            session: session,
          ),
        );
      }
    });
  }

  void _onState(_Session session) {
    if (!_current(session)) return;
    session.backend.setVideoMonitoringEnabled(
      !_background &&
          !casting &&
          !connectingCast &&
          !usingSystemPip &&
          session.pipBookmark == null &&
          !openingExternalPlayer,
    );
    _rememberGeometry(session);
    if (casting ||
        connectingCast ||
        usingSystemPip ||
        session.pipBookmark != null) {
      _changed();
      return;
    }
    if (session.errorRevision != session.backend.errorRevision) {
      session.errorRevision = session.backend.errorRevision;
      if (!session.initializing) {
        final failure = session.backend.failure;
        DiagnosticLog.error(
          'player.playback_failed',
          failure ?? const AppException('播放遇到问题，播放器未提供详细错误'),
          null,
          fields: {
            ..._logFields(
              session.entry,
              'playback',
              session: session,
              failure: failure,
            ),
            'recovery': _canRefresh(failure) ? 'refresh' : 'none',
          },
        );
        if (_scheduleDecoderRecovery(session)) {
          // The queued load owns reconstruction; ordinary state notifications
          // cannot schedule another attempt after _pauseFailure.
        } else if (_canRefresh(failure)) {
          _sourceRecoveryUsed = true;
          final expected = _generation, position = _retryPosition();
          loading = true;
          notice = '视频连接中断，正在刷新地址并恢复进度';
          _pauseFailure(session);
          scheduleMicrotask(() {
            if (!_current(session) || expected != _generation) return;
            unawaited(
              load(
                index,
                startPosition: position,
                playWhenReady: session.playRequested,
                refreshSource: true,
                automaticRecovery: true,
              ),
            );
          });
        } else {
          error = failure?.message ?? '播放遇到问题，可刷新链接重试，或下载后使用其他播放器打开';
          loading = false;
          _pauseFailure(session);
          if (failure?.decoderUnavailable == true) {
            unawaited(_save(session));
          }
        }
      }
      if (!session.metadataReady.isCompleted) session.metadataReady.complete();
    }
    final state = session.backend.state;
    if (!session.initializing &&
        !session.restoringTracks &&
        !identical(session.restoredTracks, state.tracks) &&
        (session.selection.audio != null ||
            session.selection.subtitle != null)) {
      unawaited(_restoreSelection(session));
    }
    if (state.duration > Duration.zero && resumedFrom >= state.duration) {
      resumedFrom = Duration.zero;
      unawaited(_command((backend) => backend.seek(Duration.zero)));
    }
    if (_atEnd(session) &&
        !session.completionHandled &&
        !loading &&
        error.isEmpty) {
      session.completionHandled = true;
      unawaited(_completed(session));
    }
    _watchRecovery(session);
    _maybePrepareNext(session);
    _changed();
  }

  bool _atEnd(_Session session) {
    final state = session.backend.state;
    return state.completed ||
        (sleepTimer.mode != PlaybackSleepMode.episode &&
            !sleepTimer.stopped &&
            preferences.autoNext &&
            canNext &&
            preferences.skipOutroSeconds > 0 &&
            state.playing &&
            state.duration.inSeconds >
                preferences.skipIntroSeconds +
                    preferences.skipOutroSeconds +
                    5 &&
            state.position >=
                state.duration -
                    Duration(seconds: preferences.skipOutroSeconds));
  }

  void _rememberGeometry(_Session session) {
    if (!session.entry.video) return;
    final geometry = session.backend.videoGeometry;
    if (geometry == null || geometry == session.geometry) return;
    session.geometry = geometry;
    if (!session.metadataReady.isCompleted) session.metadataReady.complete();
    unawaited(
      history
          .saveVideoGeometry(session.entry.key, geometry)
          .catchError((Object _) {}),
    );
  }

  Future<void> _completed(_Session session) async {
    if (sleepTimer.mode == PlaybackSleepMode.episode) {
      await sleepTimer.finishEpisode();
    }
    await _save(session, completed: true);
    sleepTimer.checkDeadline();
    if (_current(session) &&
        session.completionHandled &&
        _atEnd(session) &&
        preferences.autoNext &&
        !sleepTimer.stopped &&
        sleepTimer.mode != PlaybackSleepMode.episode &&
        _playWhenReady &&
        canNext &&
        _canPlayInBackground) {
      await load(nextIndex!, automaticAdvance: true);
    }
  }

  Future<void> _releaseSafely(DownloadSpec source) async {
    try {
      await release(source);
    } catch (_) {
      notice = '临时文件清理已保留为待处理任务';
      _changed();
    }
  }

  Future<void> _save(_Session session, {bool? completed}) async {
    if (_independentBookmark case final bookmark?) {
      if (session.entry.key == current.key) {
        await history.save(session.entry.key, bookmark);
        return;
      }
    }
    final state = identical(_session, session) && usingSystemPip
        ? _pipSession!.state
        : identical(_session, session) && casting
        ? _cast!.bookmarkState
        : session.pipBookmark ?? session.castBookmark ?? session.backend.state;
    final finished =
        completed ?? (state.completed || session.completionHandled);
    if (!session.opened ||
        state.duration <= Duration.zero ||
        (state.position <= Duration.zero &&
            !session.positionWasSet &&
            !finished)) {
      return;
    }
    final value = PlaybackBookmark(
      name: session.entry.name,
      source: session.entry.source,
      position: clampPlaybackPosition(state.position, state.duration),
      duration: state.duration,
      completed: finished,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    try {
      await history.save(session.entry.key, value);
    } catch (_) {
      notice = '播放进度未能保存，请检查存储空间';
      _changed();
    }
  }

  Future<void> saveProgress() async {
    final session = _session;
    if (session != null) await _save(session);
  }

  Future<void> _retire(_Session? session) async {
    if (session == null) return;
    await (session.closing ??= _retireOnce(session));
  }

  Future<void> _pauseForRetirement(_Session? session) {
    if (session == null) return Future.value();
    return session.retirementPause ??= () async {
      try {
        await session.backend.pause();
      } catch (_) {
        // Closing still stops native I/O if the pause command fails.
      }
    }();
  }

  Future<void> _retireOnce(_Session session) async {
    session.closed = true;
    _stopRecoveryWatch(session);
    if (!session.metadataReady.isCompleted) session.metadataReady.complete();
    session.backend.removeListener(session.listener);
    // Stop audio before disk writes, subtitle commands or source cleanup.
    await _pauseForRetirement(session);
    // Capture the bookmark before releasing the backend, but do not keep a
    // decoder and its buffers alive while the state store is writing downloads.
    final saved = session.retirementSave ??= _save(session);
    // The store publishes pending progress immediately; close joins this task.
    _trackAhead(saved);
    await session.subtitleGate.run(() async {});
    try {
      await session.backend.close();
      session.nativeClosed = true;
    } catch (_) {
      notice = '播放器关闭未完成，临时文件已保留';
      _changed();
      return;
    }
    await session.selection.release();
    await _releaseSafely(session.source);
  }

  Future<void> _command(
    Future<void> Function(PlaybackBackend backend) action, {
    String operation = 'control',
    bool whileLoading = false,
  }) async {
    final session = _session;
    if (session == null ||
        closed ||
        (loading && !whileLoading) ||
        error.isNotEmpty) {
      return;
    }
    try {
      await action(session.backend);
    } catch (error, stack) {
      if (_current(session)) {
        DiagnosticLog.error(
          'player.command_failed',
          error,
          stack,
          fields: {
            ..._logFields(session.entry, 'command', session: session),
            'operation': operation,
          },
        );
        notice = '播放操作未能完成，请重试';
        _changed();
      }
    }
  }

  Future<void> play() async {
    if (closed) return;
    if (usingSystemPip) {
      sleepTimer.acknowledgePlay();
      _playWhenReady = true;
      await _pipSession!.playback.play();
      return;
    }
    if (casting) {
      sleepTimer.acknowledgePlay();
      _playWhenReady = true;
      await _cast!.play();
      return;
    }
    sleepTimer.acknowledgePlay();
    final sleepRevision = sleepTimer.stopRevision;
    _externalRevision++;
    _externalScope?.cancel();
    if (_externalStream != null) await _stopExternalPlayback();
    _independentBookmark = null;
    if (closed) return;
    final session = _session;
    if (session != null && session.pipBookmark != null) {
      await _restorePipBookmark(session);
      if (!_current(session) || !_visible) return;
    }
    _playWhenReady = true;
    _session?.playRequested = true;
    await _command((backend) async {
      await beforePlay?.call();
      if (closed || !_canPlayInBackground || !_playWhenReady) return;
      if (backend.state.completed) {
        _session?.completionHandled = false;
        await backend.seek(Duration.zero);
      }
      if (sleepRevision != sleepTimer.stopRevision || sleepTimer.stopped) {
        return;
      }
      await backend.play();
      if (sleepTimer.stopped) await backend.pause();
    }, operation: 'play');
  }

  Future<void> pause({
    bool save = true,
    bool preserveLockedBoost = false,
  }) async {
    if (closed) return;
    if (usingSystemPip) {
      _playWhenReady = false;
      await _pipSession!.playback.pause();
      if (save) await saveProgress();
      return;
    }
    if (casting && _cast!.connected) {
      _playWhenReady = false;
      await _cast!.pause();
      if (save) await saveProgress();
      return;
    }
    _playWhenReady = false;
    _discardPrepared();
    _session?.aheadAttempted = false;
    _session?.playRequested = false;
    await _command(
      (backend) => backend.pause(),
      operation: 'pause',
      whileLoading: true,
    );
    // Loading may have no backend yet, so no player stream will publish pause.
    // Notify native background ownership even in that case.
    _changed();
    if (!preserveLockedBoost || !boostLocked) await endBoost();
    if (save) await saveProgress();
  }

  // Playback controls retain a locked speed; lifecycle pauses still clear it.
  Future<void> toggle() =>
      state.playing ? pause(preserveLockedBoost: true) : play();
  Future<void> seek(Duration position) async {
    final target = clampPlaybackPosition(position, state.duration);
    if (usingSystemPip) {
      await _pipSession!.playback.seek(target);
      await saveProgress();
      return;
    }
    if (casting) {
      await _cast!.seek(target);
      await saveProgress();
      return;
    }
    if (state.duration - target > const Duration(seconds: 45)) {
      _discardPrepared();
      _session?.aheadAttempted = false;
    }
    if (ready) {
      final session = _session;
      if (session != null) {
        session.positionWasSet = true;
        _stopRecoveryWatch(session);
      }
      if (target < state.duration) _session?.completionHandled = false;
    }
    await _command((backend) => backend.seek(target), operation: 'seek');
    await saveProgress();
  }

  Future<void> skip(int seconds) =>
      seek(state.position + Duration(seconds: seconds));
  Future<void> fromBeginning() async {
    resumedFrom = Duration.zero;
    await seek(Duration.zero);
    final session = _session;
    if (session != null && session.backend.state.duration > Duration.zero) {
      await history.save(
        session.entry.key,
        PlaybackBookmark(
          name: session.entry.name,
          position: Duration.zero,
          duration: session.backend.state.duration,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    await play();
  }

  Future<void> retry() => load(
    index,
    startPosition: _retryPosition(),
    playWhenReady: true,
    refreshSource: !playbackRuntimeFailed,
  );
  Future<void> previous() =>
      canPrevious ? load(previousIndex!) : Future.value();
  Future<void> next() => canNext ? load(nextIndex!) : Future.value();
  Future<void> updatePreferences(
    PlaybackPreferences value, {
    bool save = true,
  }) async {
    final previous = _persistedPreferences, folder = folderKey;
    preferences = value;
    backend?.setAutomaticRenderQuality(value.automaticRenderQuality);
    if (!preferences.autoNext) _discardPrepared();
    if (_background &&
        !preferences.backgroundPlayback &&
        !casting &&
        !connectingCast &&
        !usingSystemPip) {
      await pause();
    }
    _changed();
    if (save) {
      _persistedPreferences = value;
      await _preferenceGate.run(
        () => history.saveEffectivePreferences(folder, value, previous),
      );
    }
  }

  Future<void> setRate(double value) async {
    require(!casting, '电视投屏使用正常速度，倍速请在电视端调整');
    await endBoost();
    await updatePreferences(preferences.copyWith(rate: value));
    if (usingSystemPip) {
      await _pipSession!.playback.setRate(effectiveRate);
      return;
    }
    await _command((backend) => backend.setRate(effectiveRate));
  }

  Future<void> setConnections(int value) async {
    final platform = current.platform;
    await updatePreferences(
      platform == null
          ? preferences.copyWith(connections: value)
          : preferences.copyWith(
              driveConnections: {
                ...preferences.driveConnections,
                platform.key: value,
              },
            ),
    );
    // Connection limits are safe to update while the source is still opening.
    // Otherwise a choice made during buffering would wait until the next file.
    if (!closed) await backend?.setConnections(connections);
  }

  Future<void> setSegmentSizeMiB(int value) async {
    final position = state.position, playing = state.playing;
    await updatePreferences(preferences.copyWith(segmentSizeMiB: value));
    if (!closed) {
      await load(index, startPosition: position, playWhenReady: playing);
    }
  }

  Future<void> setHardwareAcceleration(bool value) async {
    final position = state.position, playing = state.playing;
    await updatePreferences(preferences.copyWith(hardwareAcceleration: value));
    if (!closed) {
      await load(index, startPosition: position, playWhenReady: playing);
    }
  }

  Future<void> setDecoderCompatibility(bool value) async {
    final position = state.position, playing = state.playing;
    await updatePreferences(preferences.copyWith(decoderCompatibility: value));
    if (!closed) {
      await load(index, startPosition: position, playWhenReady: playing);
    }
  }

  Future<void> beginBoost() async {
    if (boosting || !ready || casting || usingSystemPip) return;
    _temporaryBoostRate = preferences.boostRate;
    boostLocked = false;
    boosting = true;
    _changed();
    await _syncBoostRate();
  }

  void lockBoost() {
    if (!boosting || boostLocked || closed || casting) return;
    boostLocked = true;
    _changed();
  }

  Future<void> releaseBoost() async {
    if (!boostLocked) await endBoost();
  }

  Future<void> adjustBoost(double rate) async {
    if (!boosting || closed || casting) return;
    final value = finiteRange(
      rate,
      preferences.boostRate,
      PlaybackPreferences.minBoostRate,
      PlaybackPreferences.maxBoostRate,
    );
    if (value == _temporaryBoostRate) return;
    _temporaryBoostRate = value;
    _changed();
    await _syncBoostRate();
  }

  // Keep only the latest requested speed while a native command is in flight.
  // Releasing the gesture joins this write, so the final command restores rate.
  Future<void> _syncBoostRate() {
    final running = _boostRateSync;
    if (running != null) return running;
    final done = Completer<void>();
    _boostRateSync = done.future;
    unawaited(() async {
      try {
        while (!closed) {
          final session = _session;
          final rate = effectiveRate;
          await _command((backend) => backend.setRate(rate));
          if (closed || identical(session, _session) && rate == effectiveRate) {
            break;
          }
        }
      } finally {
        _boostRateSync = null;
        done.complete();
      }
    }());
    return done.future;
  }

  Future<void> endBoost() async {
    if (!boosting) return;
    boosting = false;
    boostLocked = false;
    _temporaryBoostRate = null;
    _changed();
    await _syncBoostRate();
  }

  Future<void> useSystemVolume(
    Future<double> Function(double) control,
    double value,
  ) async {
    if (closed) return;
    final changed = systemVolumeControl != control;
    if (changed) systemVolumeControl = control;
    syncSystemVolume(value);
    if (changed) await _command((backend) => backend.setVolume(100));
  }

  void syncSystemVolume(double value) {
    if (closed || !value.isFinite || systemVolumeControl == null) return;
    final volume = value.clamp(0, 100).toDouble();
    if (_systemVolume == volume) return;
    _systemVolume = volume;
    _changed();
  }

  Future<void> setVolume(double value, {bool save = true}) async {
    if (casting) {
      await _cast!.setVolume(value);
      return;
    }
    if (closed) return;
    final control = systemVolumeControl;
    if (control != null) {
      final volume = await control(preferences.copyWith(volume: value).volume);
      if (closed || !identical(control, systemVolumeControl)) return;
      syncSystemVolume(volume);
      preferences = preferences.copyWith(volume: _systemVolume);
      _changed();
    } else {
      preferences = preferences.copyWith(volume: value);
      _changed();
      await _command((backend) => backend.setVolume(preferences.volume));
    }
    if (save) await updatePreferences(preferences);
  }

  Future<void> setAudioTrack(AudioTrack track) async {
    final session = _session;
    if (session == null) return;
    final revision = ++session.selection.audioRevision;
    await _command(
      (backend) => session.audioGate.run(() async {
        if (!_current(session) || revision != session.selection.audioRevision) {
          return;
        }
        await backend.setAudioTrack(track);
        if (_current(session) && revision == session.selection.audioRevision) {
          session.selection.audio = track;
          session.selection.rememberAudio(track, backend.state.tracks);
          _playlistTracks = session.selection.remembered;
          await history.saveTrackSelection(
            playbackFolder(session.entry),
            session.selection.remembered,
          );
        }
      }),
    );
  }

  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    final session = _session;
    if (session == null) return;
    final revision = ++session.selection.subtitleRevision;
    _subtitleScope?.cancel();
    await _command(
      (backend) => session.subtitleGate.run(() async {
        if (!_current(session) ||
            revision != session.selection.subtitleRevision) {
          return;
        }
        await backend.setSubtitleTrack(track);
        if (!_current(session) ||
            revision != session.selection.subtitleRevision) {
          return;
        }
        session.selection.subtitle = track;
        session.selection.cloudSubtitleId = null;
        session.selection.rememberSubtitle(track, backend.state.tracks);
        _playlistTracks = session.selection.remembered;
        await history.saveTrackSelection(
          playbackFolder(session.entry),
          session.selection.remembered,
        );
        await updatePreferences(
          preferences.copyWith(subtitles: track.id != 'no'),
        );
      }),
    );
  }

  Future<void> setSubtitleDelay(double value) async {
    final target = finiteRange(value, 0, -10, 10), session = _session;
    if (session == null || !ready) return;
    await session.backend.setSubtitleDelay(target);
    if (!_current(session)) return;
    session.selection.subtitleDelay = target;
    _changed();
  }

  Future<void> setAudioDelay(double value) async {
    final target = finiteRange(value, 0, -5, 5), session = _session;
    if (session == null || !ready) return;
    await session.backend.setAudioDelay(target);
    if (!_current(session)) return;
    session.selection.audioDelay = target;
    _changed();
  }

  Future<void> attachSubtitle(File file, String name, int generation) =>
      _attachSubtitle(file, name, generation);

  Future<void> _deleteSubtitleFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // Private files can be retried by the next cache cleanup.
    }
  }

  Future<void> _attachSubtitle(
    File file,
    String name,
    int generation, {
    String? cloudSubtitleId,
    RequestScope? scope,
  }) async {
    final session = _session;
    if (session == null || closed || generation != _generation) {
      await _deleteSubtitleFile(file);
      throw const AppException('视频已切换，请为当前视频重新选择字幕');
    }
    session.selection.files.add(file);
    final revision = ++session.selection.subtitleRevision;
    if (!identical(scope, _subtitleScope)) _subtitleScope?.cancel();
    final track = SubtitleTrack.uri(file.uri.toString(), title: name);
    bool current() =>
        _current(session) &&
        revision == session.selection.subtitleRevision &&
        scope?.token.isCancelled != true;
    await session.subtitleGate.run(() async {
      if (!current()) return;
      await session.backend.setSubtitleTrack(track);
      if (!current()) return;
      session.selection.subtitle = track;
      session.selection.cloudSubtitleId = cloudSubtitleId;
      await updatePreferences(preferences.copyWith(subtitles: true));
    });
  }

  Future<void> enqueueDownload(
    Future<void> Function(DownloadSpec source) enqueue,
  ) async {
    final source = await acquireForDownload();
    var transferred = false;
    try {
      await enqueue(source);
      // Cloud downloads retain their source lease. BT downloads store torrent
      // metadata and never own the player's temporary loopback stream.
      transferred = !source.isTorrent;
    } finally {
      if (!transferred) await _releaseSafely(source);
    }
  }

  Future<DownloadSpec> acquireForDownload() async {
    checkDownload?.call();
    checkSource?.call();
    require(!closed, '播放器已关闭');
    final session = _session;
    if (prepareDownload == null &&
        session != null &&
        session.backend.failure?.sourceFailure != true) {
      retain(session.source);
      return session.source;
    }
    final expected = _generation, entry = current, scope = RequestScope();
    final source =
        await (prepareDownload ??
            (session?.backend.failure?.sourceFailure == true
                ? refresh ?? prepare
                : prepare))(entry, scope);
    try {
      checkSource?.call();
      checkDownload?.call();
      require(!closed && expected == _generation, '视频已切换，请重新添加下载');
      return source;
    } catch (_) {
      await _releaseSafely(source);
      rethrow;
    }
  }

  Future<void> background({required bool pictureInPicture}) async {
    if (closed) return;
    _visible = false;
    _background = !pictureInPicture;
    _session?.backend.setVideoMonitoringEnabled(!_background);
    if (pictureInPicture ||
        casting ||
        connectingCast ||
        _castTarget != null ||
        backgroundPlaybackEnabled) {
      await endBoost();
      await saveProgress();
      return;
    }
    await pause();
  }

  void backgroundPlaybackFailed() {
    if (closed) return;
    notice = '后台播放暂不可用，请返回应用后重新开启';
    if (_background) unawaited(pause());
    _changed();
  }

  void foreground() {
    _visible = true;
    _background = false;
    _session?.backend.setVideoMonitoringEnabled(true);
    sleepTimer.checkDeadline();
    final session = _session;
    if (session != null && session.pipBookmark != null && !usingSystemPip) {
      unawaited(
        _restorePipBookmark(session).catchError((
          Object error,
          StackTrace stack,
        ) {
          DiagnosticLog.error('player.system_pip_foreground', error, stack);
        }),
      );
    }
  }

  Future<bool> openExternalPlayer(
    Future<bool> Function(String url, String title, Duration position) open, {
    bool directLink = false,
  }) async {
    require(!closed && !loading && hasVideo, '请等待视频地址准备完成');
    require(!openingExternalPlayer, '正在选择第三方播放器');
    require(!casting && !connectingCast, '请先断开电视投屏');
    require(!usingSystemPip && !preparingSystemPip, '请先退出画中画');
    checkSource?.call();
    openingExternalPlayer = true;
    final revision = ++_externalRevision, generation = _generation;
    final scope = _externalScope = RequestScope();
    final wasPlaying = state.playing;
    final position = _retryPosition();
    final entry = current;
    var launched = false;
    DownloadSpec? unowned;
    ExternalPlaybackStream? stream;
    bool currentRequest() =>
        !closed &&
        generation == _generation &&
        revision == _externalRevision &&
        !scope.token.isCancelled;
    void check() {
      require(currentRequest(), '视频已切换，请重新选择第三方播放器');
      checkSource?.call();
    }

    _changed();
    try {
      await _stopExternalPlayback();
      check();
      final session = _session;
      if (session != null && session.backend.failure?.sourceFailure != true) {
        retain(session.source);
        unowned = session.source;
      } else {
        unowned = await (refresh ?? prepare)(entry, scope);
      }
      check();
      final directUrl = directLink ? _iosExternalUrl(unowned) : null;
      stream = externalStreamFactory(unowned);
      _externalStream = stream;
      _externalSource = unowned;
      unowned = null;
      await pause();
      // Normal controls report a failed pause as a notice. Handoff must stop
      // the old audio before another app starts, so propagate a retry failure.
      if (state.playing) await backend?.pause();
      check();
      if (!directLink) await stream.start();
      check();
      launched = await open(directUrl ?? stream.url, entry.name, position);
      check();
      return launched;
    } finally {
      if (!launched || !currentRequest()) {
        if (identical(_externalStream, stream)) await _stopExternalPlayback();
      }
      if (unowned != null) await _releaseSafely(unowned);
      if (identical(_externalScope, scope)) _externalScope = null;
      openingExternalPlayer = false;
      _changed();
      if (!launched &&
          wasPlaying &&
          currentRequest() &&
          !sleepTimer.stopped &&
          !_background &&
          ready) {
        await play();
      }
    }
  }

  Future<void> _stopExternalPlayback() async {
    final stream = _externalStream, source = _externalSource;
    _externalStream = null;
    _externalSource = null;
    try {
      await stream?.close();
    } finally {
      if (source != null) await _releaseSafely(source);
    }
  }

  bool floating = false;
  PlaybackBookmark? _independentBookmark;
  Future<void> saveIndependentProgress(PlaybackBookmark bookmark) {
    if (closed || !floating) return Future.value();
    _independentBookmark = bookmark;
    final saved = history.save(current.key, bookmark).catchError((Object _) {
      notice = '播放进度未能保存，请检查存储空间';
      _changed();
    });
    _trackAhead(saved);
    return saved;
  }

  void retireIndependentDecoder() {
    if (closed || !floating || !playingExternally) return;
    final session = _session;
    if (session == null) return;
    _session = null;
    _saveTimer?.cancel();
    _discardPrepared();
    // The independent window has its own decoder. Its transport retains the
    // source while this original decoder releases buffers and native threads.
    _trackAhead(_retire(session));
    _changed();
  }

  Future<void> close({bool force = false}) {
    if (floating && !force) return Future.value();
    return _closeFuture ??= _close();
  }

  Future<void> _close() async {
    closed = true;
    sleepTimer.removeListener(_onSleepChanged);
    sleepTimer.dispose();
    sourceProgress.close();
    sourceProgress.removeListener(_changed);
    ++_generation;
    _externalRevision++;
    _externalScope?.cancel();
    _pipRevision++;
    _pipScope?.cancel();
    _scope?.cancel();
    _subtitleScope?.cancel();
    _discardPrepared();
    _saveTimer?.cancel();
    final session = _session;
    if (_pipSession != null) session?.pipBookmark = _pipSession!.state;
    if (_cast != null) session?.castBookmark = _cast!.bookmarkState;
    _session = null;
    unawaited(_pauseForRetirement(session));
    // Publish the captured bookmark before the caller can open this video
    // again. Native/cast shutdown may yield before retirement otherwise saves.
    if (session != null) session.retirementSave ??= _save(session);
    final selection = _selection;
    _selection = null;
    await _stopSystemPip();
    await _stopExternalPlayback();
    await _stopCast();
    await _retire(session);
    await selection?.release();
    // Late source resolutions still own cleanup leases, even after the route is gone.
    await Future.wait(_inflightLoads.toList());
    await Future.wait(_subtitleLoads.toList());
    await Future.wait(_aheadTasks.toList());
    await _settleCastTasks();
    await _castDisconnecting;
    await sleepTimer.settle();
    await _preferenceGate.run(() async {});
    await history.store.flush();
    super.dispose();
  }
}
