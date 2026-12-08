import 'dart:async';
import '../diagnostics/app_log.dart';
import '../platform/playback_device.dart';
import 'playback_controller.dart';

/// Keeps the native audio session current even when Flutter stops drawing frames.
class PlaybackBackground {
  PlaybackBackground(this.controller, this.device) {
    controller.addListener(_changed);
  }

  final PlaybackController controller;
  final PlaybackDevice device;
  bool _disposed = false;
  int _revision = 0;
  Object? _lastState;
  Future<void> _pending = Future.value();

  void _changed() => unawaited(sync());

  Future<void> sync({bool preparing = false}) {
    if (_disposed) return Future.value();
    final enabled =
        device.supportsBackgroundPlayback &&
        controller.preferences.backgroundPlayback &&
        !controller.closed &&
        !controller.casting &&
        !controller.connectingCast &&
        !controller.usingSystemPip &&
        !controller.openingExternalPlayer;
    final playing =
        !controller.casting &&
        !controller.connectingCast &&
        !controller.usingSystemPip &&
        !controller.openingExternalPlayer &&
        controller.error.isEmpty &&
        controller.wantsPlayback &&
        (preparing || controller.loading || controller.state.playing);
    final title = controller.current.name;
    final state = (enabled, playing, title);
    if (_lastState == state &&
        !(preparing && enabled && !controller.backgroundPlaybackReady)) {
      return _pending;
    }
    _lastState = state;
    final revision = ++_revision;
    if (!enabled) controller.backgroundPlaybackReady = false;
    return _pending = () async {
      try {
        await device.updateBackgroundPlayback(
          enabled: enabled,
          playing: playing,
          title: title,
        );
        if (!_disposed && revision == _revision) {
          controller.backgroundPlaybackReady = enabled;
        }
      } catch (error, stack) {
        DiagnosticLog.error('player.background_session', error, stack);
        if (!_disposed && revision == _revision) {
          controller.backgroundPlaybackReady = false;
          controller.backgroundPlaybackFailed();
        }
      }
    }();
  }

  void dispose() {
    _disposed = true;
    controller.backgroundPlaybackReady = false;
    controller.removeListener(_changed);
  }
}
