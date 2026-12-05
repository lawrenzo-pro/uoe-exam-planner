import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SettingsStore {
  const SettingsStore({this._storage = const FlutterSecureStorage()});

  static const _apiKeyName = 'gemini_api_key';
  static const _modelName = 'gemini_model';

  final FlutterSecureStorage _storage;

  Future<String?> readApiKey() => _storage.read(key: _apiKeyName);

  Future<void> writeApiKey(String apiKey) async {
    if (apiKey.trim().isEmpty) {
      await _storage.delete(key: _apiKeyName);
    } else {
      await _storage.write(key: _apiKeyName, value: apiKey.trim());
    }
  }

  Future<String?> readModel() => _storage.read(key: _modelName);

  Future<void> writeModel(String model) =>
      _storage.write(key: _modelName, value: model);
}
