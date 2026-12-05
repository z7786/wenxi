import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
// Exercise the vendored Android controller on the real Windows mpv handle;
// platform Surface operations are mocked, never claimed as device rendering.
// ignore: implementation_imports
import 'package:media_kit_video/src/video_controller/android_video_controller/real.dart';
import 'package:asterlink/playback/media_backend.dart';
import 'package:asterlink/domain/models.dart';
import 'support.dart';

class _FixtureOutput extends PlatformVideoController {
  _FixtureOutput(super.player, super.configuration);
  @override
  Future<void> setSize({int? width, int? height}) async {}
}

class _RecordingNative extends NativePlayer {
  _RecordingNative({this.platformOnly = false})
    : super(configuration: const PlayerConfiguration(libass: true, vo: 'null'));
  final bool platformOnly;
  final properties = <(String, String)>[];
  int seeks = 0;
  void emitVideoParams(VideoParams value) => videoParamsController.add(value);
  void emitErrorLog(String prefix, String text) =>
      logController.add(PlayerLog(prefix: prefix, level: 'error', text: text));
  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    properties.add((property, value));
    if (!platformOnly) {
      await super.setProperty(
        property,
        value,
        waitForInitialization: waitForInitialization,
      );
    }
  }

  @override
  Future<void> seek(Duration position, {bool synchronized = true}) async {
    seeks++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library =
      Platform.environment['ASTERLINK_MPV_LIBRARY'] ??
      '.local/player-test/libmpv/libmpv-2.dll';
  group(
    'Vendored output and native property traffic',
    () {
      setUpAll(() => MediaKit.ensureInitialized(libmpv: library));
      const channel = MethodChannel('com.alexmercerind/media_kit_video');
      tearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      for (final hardware in [true, false]) {
        test(
          'Windows compatibility sets real mpv copy-back mode with hardware=$hardware',
          () async {
            debugDefaultTargetPlatformOverride = TargetPlatform.windows;
            addTearDown(() => debugDefaultTargetPlatformOverride = null);
            final native = _RecordingNative();
            await native.setProperty('ao', 'null');
            await native.setProperty('hwdec', hardware ? 'auto' : 'no');
            final player = Player(platformPlayer: native);
            final backend = MediaKitBackend(
              video: true,
              hardwareAcceleration: hardware,
              player: player,
            );
            // No native texture exists in a Flutter unit test. Supply only
            // its configuration; property writes below use the real mpv handle.
            backend.videoController!.platform.complete(
              _FixtureOutput(
                player,
                VideoControllerConfiguration(hwdec: hardware ? 'auto' : 'no'),
              ),
            );
            native.videoControllerCompleter.complete();
            try {
              native.properties.clear();
              await backend.setDecoderCompatibility(true);
              expect(
                await native.getProperty('hwdec'),
                hardware ? 'auto-copy' : 'no',
              );
              expect(
                native.properties,
                hardware ? [('hwdec', 'auto-copy')] : isEmpty,
              );
              expect(
                backend.diagnosticFields['decoderCompatibilityRequested'],
                hardware,
              );
              await backend.setDecoderCompatibility(false);
              expect(
                await native.getProperty('hwdec'),
                hardware ? 'auto' : 'no',
              );
              expect(native.seeks, 0);
            } finally {
              await backend.close();
            }
          },
        );
      }
      test(
        'A released MediaCodec during playback reports once without END_FILE',
        () async {
          final native = _RecordingNative();
          await native.setProperty('ao', 'null');
          final player = Player(platformPlayer: native);
          final backend = MediaKitBackend(video: true, player: player);
          backend.videoController!.platform.complete(
            _FixtureOutput(player, const VideoControllerConfiguration()),
          );
          native.videoControllerCompleter.complete();
          addTearDown(backend.close);
          final failures = <int>[];
          final subscription = native.playbackFailures.listen(failures.add);
          addTearDown(subscription.cancel);
          await backend.open(
            DownloadSpec(
              url: File('test/fixtures/player-sample.mkv').absolute.path,
              fileName: 'sample.mkv',
            ),
            Duration.zero,
          );
          const released =
              'amediacodec: flush() is valid only at Executing states; currently at Released state';
          Future<void> emit(String prefix, String text) async {
            final delivered = player.stream.log.firstWhere(
              (entry) => entry.text == text,
            );
            native.emitErrorLog(prefix, text);
            await delivered;
          }

          await emit('ffmpeg', released);
          expect(backend.failure, isNull);
          await backend.play();
          await until(
            () =>
                player.state.playing &&
                player.state.position.inMilliseconds > 100,
          );
          await emit(
            'ffmpeg/video',
            'h264_mediacodec: Both surface and native_window are NULL',
          );
          await emit(
            'vo/gpu/aimagereader',
            'acquireLatestImage failed: -30001',
          );
          await emit('ffmpeg/audio', released);
          await emit(
            'ffmpeg/video',
            'h264_mediacodec: Failed to dequeue output buffer (status=-542398533)',
          );
          expect(backend.errorRevision, 0);
          await emit('ffmpeg', released);
          await emit(
            'ffmpeg/video',
            'h264_mediacodec: Failed to dequeue output buffer (status=-542398533)',
          );
          expect(backend.failure?.decoderUnavailable, isTrue);
          expect(backend.errorRevision, 1);
          expect(failures, isEmpty);
        },
      );
      for (final emulator in [false, true]) {
        test(
          'Android resize retains seek and playback state, emulator=$emulator',
          () async {
            final sizes = <(int, int)>[];
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(channel, (call) async {
                  if (call.method == 'Utils.IsEmulator') return emulator;
                  if (call.method == 'VideoOutputManager.SetSurfaceSize') {
                    final args = call.arguments as Map;
                    sizes.add((
                      int.parse(args['width']),
                      int.parse(args['height']),
                    ));
                  }
                  return null;
                });
            final native = _RecordingNative(platformOnly: true);
            final player = Player(platformPlayer: native);
            try {
              final output =
                  await AndroidVideoController.create(
                        player,
                        const VideoControllerConfiguration(),
                      )
                      as AndroidVideoController;
              expect(
                output.configuration.hwdec,
                emulator ? 'no' : 'mediacodec,mediacodec-copy',
              );
              output.wid.value = 123;
              native.emitVideoParams(
                const VideoParams(dw: 3840, dh: 2160, rotate: 0),
              );
              await until(() => sizes.isNotEmpty);
              await output.setSize(width: 1920, height: 1080);
              expect(sizes.last, (1920, 1080));
              final count = sizes.length;
              await output.setSize(width: 1920, height: 1080);
              expect(sizes.length, count);
              native.properties.clear();
              await output.setSize(width: 960, height: 540);
              expect(
                native.properties,
                containsAllInOrder([
                  ('vo', 'null'),
                  ('android-surface-size', '960x540'),
                  ('wid', '123'),
                  ('vo', 'gpu'),
                ]),
              );
              output.wid.value = 0;
              await output.widListener();
              expect(native.properties.last, ('vo', 'null'));
              output.wid.value = 456;
              await output.widListener();
              expect(native.properties.last, ('vo', 'gpu'));
              expect(native.seeks, 0);
              expect(player.state.playing, isFalse);
              await output.setSize();
              expect(sizes.last, (3840, 2160));
            } finally {
              await player.dispose();
            }
          },
        );
      }
      test(
        'Changing subtitle position only writes sub-pos after initial styling',
        () async {
          final native = _RecordingNative();
          final backend = MediaKitBackend(
            video: false,
            player: Player(platformPlayer: native),
          );
          try {
            await native.setProperty('ao', 'null');
            native.properties.clear();
            await backend.setSubtitlePresentation(
              size: 22,
              height: 1080,
              bottom: .1,
            );
            expect(native.properties, hasLength(11));
            expect(native.properties, contains(('sub-color', '#FFffffff')));
            expect(native.properties, contains(('sub-ass-style-overrides', '')));
            native.properties.clear();
            await backend.setSubtitlePresentation(
              size: 22,
              height: 1080,
              bottom: .2,
            );
            expect(native.properties, [('sub-pos', '80')]);
            native.properties.clear();
            await backend.setSubtitlePresentation(
              size: 22,
              height: 1080,
              bottom: .2,
            );
            expect(native.properties, isEmpty);
          } finally {
            await backend.close();
          }
        },
      );
    },
    skip: !Platform.isWindows || !File(library).existsSync(),
  );
}
