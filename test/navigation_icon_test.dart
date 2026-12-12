import 'dart:ui' as ui;
import 'package:asterlink/ui/app_navigation.dart';
import 'package:asterlink/ui/navigation_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final rail in [false, true]) {
    testWidgets('All navigation icons paint in the first frame; rail=$rail', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(rail ? 1100 : 393, 864));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (var entry = 0; entry < 2; entry++) {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: rail
                  ? AppNavigation(
                      rail: true,
                      selectedIndex: 0,
                      onSelected: (_) {},
                    )
                  : null,
              bottomNavigationBar: rail
                  ? null
                  : AppNavigation(selectedIndex: 0, onSelected: (_) {}),
            ),
          ),
        );
        // No settle, asset precache, or extra frame before inspecting painters.
        expect(find.byType(NavigationIcon), findsNWidgets(5));
        final icons = find.byType(NavigationIcon).evaluate().toList();
        for (final icon in icons) {
          final paint = find.descendant(
            of: find.byWidget(icon.widget),
            matching: find.byType(CustomPaint),
          );
          final render = tester.renderObject<RenderCustomPaint>(paint);
          final bytes = (await tester.runAsync(() async {
            final recorder = ui.PictureRecorder();
            render.painter!.paint(Canvas(recorder), render.size);
            final picture = recorder.endRecording();
            final image = await picture.toImage(26, 26);
            try {
              return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
            } finally {
              image.dispose();
              picture.dispose();
            }
          }))!;
          var painted = 0;
          for (var i = 3; i < bytes.lengthInBytes; i += 4) {
            if (bytes.getUint8(i) > 0) painted++;
          }
          expect(painted, greaterThan(40));
        }
        expect(tester.takeException(), isNull);
      }
    });
  }
}
