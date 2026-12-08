import 'dart:async';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/domain/playback.dart';
import 'package:asterlink/playback/playback_background.dart';
import 'player_support.dart';
import 'support.dart';

class BackgroundDevice extends FakePlaybackDevice {
  @override
  bool get supportsBackgroundPlayback => true;
  final states = <({bool enabled, bool playing, String title})>[];
  Future<void>? barrier;
  bool fail = false;
  @override
  Future<void> updateBackgroundPlayback({
    required bool enabled,
    required bool playing,
    required String title,
  }) async {
    states.add((enabled: enabled, playing: playing, title: title));
    await barrier;
    if (fail) throw StateError('background service denied');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Background preference defaults off and persists globally', () async {
    expect(PlaybackPreferences.fromJson({}).backgroundPlayback, isFalse);
    final f = PlaybackFixture();
    addTearDown(f.controller.close);
    await f.controller.updatePreferences(
      f.controller.preferences.copyWith(backgroundPlayback: true),
    );
    expect(f.history.preferences.backgroundPlayback, isTrue);
    expect(
      PlaybackPreferences.fromJson(
        f.controller.preferences.toJson(),
      ).backgroundPlayback,
      isTrue,
    );
  });

  for (final ready in [false, true]) {
    test('Background playback requires native readiness: $ready', () async {
      final f = PlaybackFixture(
        data: {
          'playbackPreferences': {'backgroundPlayback': true},
        },
      );
      addTearDown(f.controller.close);
      await f.controller.start();
      f.controller.backgroundPlaybackReady = ready;
      await f.controller.background(pictureInPicture: false);
      expect(f.current.state.playing, ready);
      expect(f.current.videoMonitoring, isFalse);
      await f.controller.pause();
      f.controller.foreground();
      expect(f.current.state.playing, isFalse);
      expect(f.current.videoMonitoring, isTrue);
    });
  }

  test(
    'Loading, next episode and remote play continue while screen is off',
    () async {
      final f = PlaybackFixture(
        data: {
          'playbackPreferences': {'backgroundPlayback': true},
        },
      );
      final d = BackgroundDevice();
      final background = PlaybackBackground(f.controller, d);
      f.controller.beforePlay = () => background.sync(preparing: true);
      addTearDown(() async {
        background.dispose();
        await f.controller.close();
      });
      final gate = Completer<void>();
      f.prepareBarrier = (_, _) => gate.future;
      final opening = f.controller.start();
      await until(() => f.preparations == 1);
      await background.sync();
      await f.controller.background(pictureInPicture: false);
      gate.complete();
      await opening;
      expect(f.current.state.playing, isTrue);
      expect(f.current.videoMonitoring, isFalse);
      f.current.emit(f.current.state.copyWith(completed: true));
      await until(() => f.controller.index == 1 && !f.controller.loading);
      expect(f.current.state.playing, isTrue);
      await f.controller.pause();
      await background.sync();
      expect(d.states.last.playing, isFalse);
      await f.controller.play();
      expect(f.current.state.playing, isTrue);
      expect(f.current.videoMonitoring, isFalse);
      await f.controller.updatePreferences(
        f.controller.preferences.copyWith(backgroundPlayback: false),
      );
      await background.sync();
      expect(f.current.state.playing, isFalse);
      expect(d.states.last.enabled, isFalse);
    },
  );

  test(
    'Native failure stops background audio and explicit play retries',
    () async {
      final f = PlaybackFixture(
        data: {
          'playbackPreferences': {'backgroundPlayback': true},
        },
      );
      final d = BackgroundDevice();
      final background = PlaybackBackground(f.controller, d);
      addTearDown(() async {
        background.dispose();
        await f.controller.close();
      });
      await f.controller.start();
      await background.sync();
      await f.controller.background(pictureInPicture: false);
      final gate = Completer<void>();
      d.barrier = gate.future;
      d.fail = true;
      final pending = background.sync(preparing: true);
      // Force a distinct state so the next update reaches the failing bridge.
      await f.controller.pause();
      final failed = background.sync();
      gate.complete();
      await pending;
      await failed;
      expect(f.controller.backgroundPlaybackReady, isFalse);
      expect(f.current.state.playing, isFalse);
      expect(f.controller.notice, contains('后台播放暂不可用'));
      d.fail = false;
      await background.sync(preparing: true);
      expect(f.controller.backgroundPlaybackReady, isTrue);
      background.dispose();
    },
  );

  test(
    'Late native readiness cannot survive disabling or disposing the session',
    () async {
      for (final dispose in [false, true]) {
        final f = PlaybackFixture(
          data: {
            'playbackPreferences': {'backgroundPlayback': true},
          },
        );
        final d = BackgroundDevice();
        final gate = Completer<void>();
        d.barrier = gate.future;
        final background = PlaybackBackground(f.controller, d);
        await f.controller.start();
        final pending = background.sync();
        if (dispose) {
          background.dispose();
        } else {
          await f.controller.updatePreferences(
            f.controller.preferences.copyWith(backgroundPlayback: false),
          );
        }
        gate.complete();
        await pending;
        await background.sync();
        expect(f.controller.backgroundPlaybackReady, isFalse);
        background.dispose();
        await f.controller.close();
      }
    },
  );

  test('Sleep deadline stops audio while background playback is enabled', () {
    fakeAsync((clock) {
      final origin = DateTime(2026);
      final f = PlaybackFixture(
        now: () => origin.add(clock.elapsed),
        data: {
          'playbackPreferences': {'backgroundPlayback': true},
        },
      );
      f.controller.backgroundPlaybackReady = true;
      unawaited(f.controller.start());
      clock.flushMicrotasks();
      unawaited(f.controller.background(pictureInPicture: false));
      clock.flushMicrotasks();
      f.controller.sleepTimer.schedule(const Duration(seconds: 5));
      clock.elapse(const Duration(seconds: 5));
      clock.flushMicrotasks();
      expect(f.current.state.playing, isFalse);
      expect(f.controller.sleepTimer.stopped, isTrue);
      unawaited(f.controller.close());
      clock.flushMicrotasks();
    });
  });
}
