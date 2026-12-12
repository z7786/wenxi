import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asterlink/data/app_activity.dart';
import 'package:asterlink/data/installation_identity.dart';
import 'package:asterlink/data/state_store.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'keeps the existing identity and shares first creation with search',
    () async {
      final existing = StateStore.memory({'resourceClientId': 'a' * 32});
      expect(InstallationIdentity.forStore(existing).value, 'a' * 32);
      final fresh = StateStore.memory();
      final one = InstallationIdentity.forStore(fresh);
      final two = InstallationIdentity.forStore(fresh);
      expect(one.forSearch(), two.value);
      await two.persist();
      expect(fresh.data['resourceClientId'], one.value);
      expect(one.value, matches(RegExp(r'^[a-f0-9]{32}$')));
      expect(InstallationIdentity(fresh).value, one.value);
    },
  );

  test('foreground never waits and repeated entries/restarts report once', () {
    fakeAsync((time) {
      final store = StateStore.memory({'resourceClientId': 'a' * 32});
      final now = DateTime.utc(2026, 12, 4, 1);
      var requests = 0;
      final response = Completer<String?>();
      AppActivity create() => AppActivity(
        store,
        platform: 'windows',
        clock: () => now.add(time.elapsed),
        send: (id, platform) {
          requests++;
          expect(id, 'a' * 32);
          expect(platform, 'windows');
          return response.future;
        },
      );
      final reporter = create();
      reporter.setForeground(true);
      time.elapse(const Duration(seconds: 2));
      expect(requests, 0);
      time.elapse(const Duration(seconds: 1));
      expect(requests, 1);
      reporter.setForeground(true);
      expect(requests, 1);
      response.complete('2026-12-04');
      time.flushMicrotasks();
      expect(store.data['appActivityDay'], '2026-12-04');
      reporter.setForeground(false);
      reporter.setForeground(true);
      time.elapse(const Duration(seconds: 10));
      expect(requests, 1);
      reporter.close();
      final restarted = create()..setForeground(true);
      time.elapse(const Duration(seconds: 10));
      expect(requests, 1);
      restarted.close();
    });
  });

  test(
    'successful report does not throttle a foreground entry after midnight',
    () {
      fakeAsync((time) {
        final store = StateStore.memory({'resourceClientId': 'b' * 32});
        final now = DateTime.utc(2026, 12, 4, 15, 59, 55);
        final ids = <String>[];
        final reporter = AppActivity(
          store,
          platform: 'ios',
          clock: () => now.add(time.elapsed),
          send: (id, _) async {
            ids.add(id);
            return AppActivity.day(now.add(time.elapsed));
          },
        );
        reporter.setForeground(true);
        time.elapse(const Duration(seconds: 3));
        expect(store.data['appActivityDay'], '2026-12-04');
        reporter.setForeground(false);
        time.elapse(const Duration(seconds: 3));
        reporter.setForeground(true);
        time.elapse(const Duration(seconds: 3));
        expect(store.data['appActivityDay'], '2026-12-05');
        expect(ids, ['b' * 32, 'b' * 32]);
        reporter.close();
      });
    },
  );

  test('failure is silent and has no autonomous retry loop', () {
    fakeAsync((time) {
      var requests = 0;
      final now = DateTime.utc(2026, 12, 4);
      final store = StateStore.memory();
      final reporter = AppActivity(
        store,
        platform: 'linux',
        clock: () => now.add(time.elapsed),
        send: (_, platform) async {
          requests++;
          throw const SocketException('offline');
        },
      );
      reporter.setForeground(true);
      time.elapse(const Duration(seconds: 3));
      expect(requests, 1);
      expect(store.data['appActivityDay'], isNull);
      reporter.setForeground(false);
      reporter.setForeground(true);
      time.elapse(const Duration(seconds: 20));
      expect(requests, 1);
      time.elapse(const Duration(hours: 1));
      expect(requests, 1);
      reporter.setForeground(false);
      reporter.setForeground(true);
      time.elapse(const Duration(seconds: 3));
      expect(requests, 2);
      reporter.close();
    });
  });

  test('background, close, disabled and declined consent suppress sending', () {
    fakeAsync((time) {
      var requests = 0;
      Future<String?> send(String _, String _) async {
        requests++;
        return '2026-12-04';
      }

      final background = AppActivity(
        StateStore.memory(),
        platform: 'macos',
        send: send,
      );
      background.setForeground(true);
      background.setForeground(false);
      final closed = AppActivity(
        StateStore.memory(),
        platform: 'windows',
        send: send,
      );
      closed.setForeground(true);
      closed.close();
      final disabled = AppActivity(
        StateStore.memory(),
        platform: 'ios',
        enabled: false,
        send: send,
      )..setForeground(true);
      final declined = AppActivity(
        StateStore.memory(),
        platform: 'android',
        allowed: () async => false,
        send: send,
      )..setForeground(true);
      time.elapse(const Duration(seconds: 10));
      expect(requests, 0);
      background.close();
      disabled.close();
      declined.close();
    });
  });

  test('all supported platforms send exactly the declared platform', () {
    fakeAsync((time) {
      final sent = <String>[];
      final reporters = [
        for (final platform in AppActivity.platforms)
          AppActivity(
            StateStore.memory(),
            platform: platform,
            send: (_, platform) async {
              sent.add(platform);
              return '2026-12-04';
            },
          )..setForeground(true),
      ];
      time.elapse(const Duration(seconds: 3));
      expect(sent.toSet(), AppActivity.platforms);
      for (final reporter in reporters) {
        reporter.close();
      }
    });
  });

  test('slow response times out without storing a false successful day', () {
    fakeAsync((time) {
      final store = StateStore.memory();
      final pending = Completer<String?>();
      final reporter = AppActivity(
        store,
        platform: 'windows',
        send: (_, _) => pending.future,
      )..setForeground(true);
      time.elapse(const Duration(seconds: 8));
      expect(store.data['appActivityDay'], isNull);
      pending.complete('2026-12-04');
      time.flushMicrotasks();
      expect(store.data['appActivityDay'], isNull);
      reporter.close();
    });
  });

  test(
    'HTTP sends only two fields and accepts server day',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final received = Completer<Map<String, dynamic>>();
      server.listen((request) async {
        final body =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>;
        expect(request.uri.path, '/api/v1/client/activity');
        expect(request.uri.query, isEmpty);
        expect(request.cookies, isEmpty);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({'success': true, 'day': '2026-12-04'}),
        );
        await request.response.close();
        received.complete(body);
      });
      final store = StateStore.memory({'resourceClientId': 'c' * 32});
      final reporter = AppActivity(
        store,
        platform: 'windows',
        delay: Duration.zero,
        endpoint: 'http://127.0.0.1:${server.port}',
        clock: () => DateTime.utc(2026, 12, 4),
      );
      final saved = Completer<void>();
      store.addListener(() {
        if (store.data['appActivityDay'] != null && !saved.isCompleted) {
          saved.complete();
        }
      });
      try {
        reporter.setForeground(true);
        expect(await received.future.timeout(const Duration(seconds: 5)), {
          'installation_id': 'c' * 32,
          'platform': 'windows',
        });
        await saved.future.timeout(const Duration(seconds: 5));
        expect(store.data['appActivityDay'], '2026-12-04');
      } finally {
        reporter.close();
        await server.close(force: true);
      }
    }, _LocalHttp()),
  );
}
