import '../core/webdav_sync.dart';
import 'ui_preferences_store.dart';
import 'webdav_sync_service.dart';

class UiWebDavPreferencesStore implements WebDavPreferencesStore {
  UiWebDavPreferencesStore(this.store);

  final UiPreferencesStore store;

  @override
  Future<WebDavPreferences?> snapshot() async => store.webDavPreferences;

  @override
  Future<bool> apply(
    WebDavPreferences incoming,
    WebDavPreferences? before, {
    bool Function()? isCancelled,
  }) =>
      store.applyWebDavPreferences(incoming, before, isCancelled: isCancelled);
}
