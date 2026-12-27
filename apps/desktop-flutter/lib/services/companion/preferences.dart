import 'package:flutter/foundation.dart';

import 'client.dart';

/// Session-only settings shared by the settings route and the player panel.
/// The token intentionally never enters AppState, storage, logs, or exports.
final class CompanionPreferences extends ChangeNotifier {
  CompanionPreferences._();
  static final CompanionPreferences instance = CompanionPreferences._();

  String _address = CompanionClient.defaultAddress;
  String _token = '';
  Persona? _defaultPersona;

  String get address => _address;
  String get token => _token;
  Persona? get defaultPersona => _defaultPersona;

  void updateAddress(String value) {
    final address = value.trim();
    if (address == _address) return;
    _address = address;
    notifyListeners();
  }

  void updateToken(String value) {
    if (value == _token) return;
    _token = value;
    notifyListeners();
  }

  void updateDefaultPersona(Persona? value) {
    if (value == _defaultPersona) return;
    _defaultPersona = value;
    notifyListeners();
  }
}