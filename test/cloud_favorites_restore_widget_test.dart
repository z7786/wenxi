import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/data/classified_backup.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:asterlink/ui/app_theme.dart';
import 'package:asterlink/ui/browser_page.dart';
import 'package:asterlink/ui/cloud_favorites_page.dart';
import 'browser_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final size in [const Size(393, 864), const Size(1100, 780)]) {
    testWidgets(
      'Restored favorites stay visible and open after account binding at $size',
      (tester) async {
        final fixture = await BrowserUiFixture.create();
        addTearDown(tester.view.reset);
        try {
          final services = fixture.services;
          final session = services.cloud.bindSession(
            fixture.connector.personalSession(),
          );
          final file = (await fixture.connector.list(
            session,
            session.rootId,
            null,
          )).first;
          final folder = await services.favorites.createFolder('相册');
          await services.favorites.toggle(session, file, [
            (session.rootId, '全部文件'),
          ]);
          await services.favorites.edit(
            services.favorites.all.single.id,
            name: '',
            folderId: folder,
          );
          final raw = services.favorites.all.single.toJson();
          final source = StateStore.memory({
            'cloudFavorites': [
              {
                ...raw,
                'accountId': 'original-device',
                'session': session.withAccount('original-device').toJson(),
              },
            ],
            'cloudFavoriteFolders': services.store.data['cloudFavoriteFolders'],
          });
          final bytes = (await tester.runAsync(
            () => ClassifiedBackupRepository(
              source,
            ).create(categories: {BackupCategory.favorites}),
          ))!;
          source.dispose();
          await services.favorites.remove(services.favorites.all.single.id);
          final backup = ClassifiedBackupRepository(services.store);
          final preview = (await tester.runAsync(
            () => backup.preview(bytes, ''),
          ))!;
          await backup.restore(preview, categories: {BackupCategory.favorites});
          expect(services.favorites.all.single.needsAccount, isTrue);
          expect(services.favorites.all.single.folderId, folder);
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          await tester.pumpWidget(
            MaterialApp(
              theme: appTheme(Brightness.light).copyWith(
                platform: size.width < 600
                    ? TargetPlatform.android
                    : TargetPlatform.windows,
              ),
              home: CloudFavoritesPage(services),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('假期相册'), findsOneWidget);
          expect(find.textContaining('待关联账号'), findsOneWidget);
          await tester.tap(find.text('假期相册'));
          await tester.pumpAndSettle();
          expect(find.text('关联到本机账号'), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(services.favorites.all.single.needsAccount, isTrue);
          expect(backup.pending, hasLength(1));
          await tester.tap(find.text('假期相册'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('测试账号'));
          await tester.pumpAndSettle();
          expect(backup.pending, isEmpty);
          expect(services.favorites.all.single.needsAccount, isFalse);
          expect(services.favorites.all.single.folderId, folder);
          expect(find.byType(BrowserPage), findsOneWidget);
          expect(find.text('旧目录视频.mp4'), findsOneWidget);
          expect(fixture.connector.reads.last.$2, file.id);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await fixture.close();
        }
      },
    );
  }
}
