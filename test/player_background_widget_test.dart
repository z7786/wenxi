import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/ui/player_page.dart';
import 'playback_background_test.dart' show BackgroundDevice;
import 'player_support.dart';

class _Device extends BackgroundDevice {
  _Device(this.targetPlatform);
  @override
  final TargetPlatform targetPlatform;
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      '$platform background switch keeps screen-off audio and remote controls stop it',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(393, 864);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final fixture = PlaybackFixture();
        final device = _Device(platform);
        final directory = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('asterlink-player-background-'),
        ))!;
        addTearDown(() => removePlayerFixture(directory));
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: PlayerPage(
              fixture.controller,
              subtitleDirectory: directory,
              device: device,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(fixture.controller.ready, isTrue);
        expect(fixture.history.preferences.backgroundPlayback, isFalse);
        await tester.tap(find.byKey(const Key('player-more')));
        await tester.pumpAndSettle();
        final setting = find.byKey(const Key('player-background-playback'));
        await tester.ensureVisible(setting);
        await tester.tap(setting);
        await tester.pumpAndSettle();
        expect(fixture.history.preferences.backgroundPlayback, isTrue);
        await tester.tap(find.byTooltip('关闭面板'));
        await tester.pumpAndSettle();
        device.events.add('hidden');
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(fixture.current.state.playing, isTrue);
        device.events.add('pause');
        await tester.pump();
        expect(fixture.current.state.playing, isFalse);
        device.events.add('play');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(fixture.current.state.playing, isTrue);
        device.events.add('pause');
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(fixture.current.state.playing, isFalse);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(device.finished, isTrue);
        expect(fixture.controller.closed, isTrue);
      },
    );
  }
}
