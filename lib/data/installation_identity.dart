import 'dart:async';

import '../core/crypto_box.dart';
import '../core/json.dart';
import 'state_store.dart';

/// The existing random search identity, shared across services in one install.
class InstallationIdentity {
  InstallationIdentity(this.store);
  static final _instances = Expando<InstallationIdentity>();
  static InstallationIdentity forStore(StateStore store) =>
      _instances[store] ??= InstallationIdentity(store);

  final StateStore? store;
  String? _value;
  Future<void>? _saving;

  String get value {
    final saved = store?.data.str('resourceClientId') ?? '';
    _value ??= RegExp(r'^[a-f0-9]{32}$').hasMatch(saved)
        ? saved
        : CryptoBox.random(
            16,
          ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return _value!;
  }

  Future<void> persist() {
    final state = store;
    final id = value;
    if (state == null || state.data.str('resourceClientId') == id) {
      return Future.value();
    }
    return _saving ??= state
        .change<void>((data) {
          data['resourceClientId'] = id;
        })
        .whenComplete(() => _saving = null);
  }

  String forSearch() {
    final id = value;
    // Preview remains independent of optional persistence errors/latency.
    unawaited(persist().catchError((Object _) {}));
    return id;
  }
}
