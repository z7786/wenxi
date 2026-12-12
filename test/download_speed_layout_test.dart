import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/app_services.dart';
import 'package:asterlink/core/json.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/domain/downloads.dart';
import 'package:asterlink/domain/models.dart';
import 'package:asterlink/download/transfer_http.dart';
import 'package:asterlink/main.dart';
import 'package:asterlink/ui/downloads_page.dart';
import 'support.dart';

const _total = 999 * 1024 * 1024 * 1024;
const _speed = 123 * 1024 * 1024;

class _SpeedHttp extends TransferHttp {
  @override
  Future<Probe> probe(String url, Map<String, String> headers) async =>
      const Probe(RemoteIdentity(_total, '"speed-fixture"', null), false);
}

class _SpeedNative extends FakeNative {
  _SpeedNative() {
    finish = false;
  }
  @override
  Future<Object?> call(String method, [Json args = const {}]) async {
    final result = await super.call(method, args);
    if (method != 'snapshot') return result;
    return {
      ...asJson(result),
      'total': _total,
      'downloaded': _total ~/ 2,
      'speed': _speed,
    };
  }
}

class _SpeedFiles extends FakeFiles {
  _SpeedFiles(super.directory);
  @override
  Future<int> freeBytes(String path) async => 1 << 50;
}

void main() {
  const capture = String.fromEnvironment('DOWNLOAD_SPEED_CAPTURE_DIR');
  var loadedFont = false;
  setUpAll(() async {
    if (capture.isEmpty) return;
    for (final (family, asset) in [
      ('MaterialIcons', 'fonts/MaterialIcons-Regular.otf'),
      (
        'packages/cupertino_icons/CupertinoIcons',
        'packages/cupertino_icons/assets/CupertinoIcons.ttf',
      ),
    ]) {
      await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
    }
    final font = File('C:/Windows/Fonts/msyh.ttc');
    if (await font.exists()) {
      await (FontLoader('SpeedFixture')..addFont(
            Future.value(ByteData.sublistView(await font.readAsBytes())),
          ))
          .load();
      loadedFont = true;
    }
  });

  for (final (size, scale, brightness) in [
    (const Size(320, 700), 1.0, Brightness.light),
    (const Size(320, 700), 1.8, Brightness.dark),
    (const Size(393, 864), 1.8, Brightness.light),
    (const Size(1100, 780), 1.0, Brightness.dark),
  ]) {
    testWidgets('Active download speeds stay readable at $size scale $scale', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final root = Directory.systemTemp.createTempSync('aster-speed-layout-');
      final services = (await tester.runAsync(
        () async => AppServices(
          controlEnabled: false,
          store: StateStore.memory(),
          dataDirectory: root,
          cacheDirectory: Directory('${root.path}/cache'),
          transport: _SpeedNative(),
          files: _SpeedFiles(Directory('${root.path}/saved')),
          http: FakeHttp(),
          transferHttp: _SpeedHttp(),
          platformFeatures: false,
        ),
      ))!;
      try {
        final id = (await tester.runAsync(() async {
          await services.downloads.initialize();
          final id = await services.downloads.enqueue(
            const DownloadSpec(
              url: 'https://example.test/video',
              fileName: '正在下载的视频.mp4',
              expectedSize: _total,
            ),
          );
          await until(
            () =>
                services.downloads.task(id)!.speed == _speed ||
                services.downloads.task(id)!.error.isNotEmpty,
          );
          expect(services.downloads.task(id)!.error, isEmpty);
          return id;
        }))!;
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: appTheme(
                brightness,
                fontFamily: loadedFont ? 'SpeedFixture' : null,
              ),
              home: Scaffold(body: DownloadsPage(services)),
            ),
          ),
        );
        expect(services.downloads.activeCount, 1);
        expect(services.downloads.task(id)!.speed, _speed);
        await tester.pump();
        for (final key in ['download-total-speed', 'download-speed-$id']) {
          final finder = find.byKey(ValueKey(key));
          expect(finder, findsOneWidget);
          final text = tester.widget<Text>(finder);
          expect(text.data, '123.00 MB/s');
          final paragraph = tester.renderObject<RenderParagraph>(finder);
          expect(paragraph.didExceedMaxLines, false);
          expect(tester.getRect(finder).left, greaterThanOrEqualTo(0));
          expect(tester.getRect(finder).right, lessThanOrEqualTo(size.width));
          expect(
            paragraph.getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: text.data!.length),
            ),
            hasLength(1),
          );
        }
        expect(tester.takeException(), isNull);
        if (capture.isNotEmpty) {
          await tester.runAsync(() async {
            final rendered =
                boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final image = await rendered.toImage(pixelRatio: 1);
            try {
              final png = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await Directory(capture).create(recursive: true);
              await File(
                '$capture/speed-${size.width.toInt()}-$scale.png',
              ).writeAsBytes(png!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() => services.close());
        await tester.runAsync(() => root.delete(recursive: true));
      }
    });
  }
}
