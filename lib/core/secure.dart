part of '../core.dart';

enum AppSecurity {
  access(isProtected: false, hidden: false),
  refresh(isProtected: false, hidden: true),
  device(isProtected: true, hidden: false),
  encrypt(isProtected: true, hidden: true);

  final bool isProtected, hidden;
  const AppSecurity({required this.isProtected, required this.hidden});
  bool get canWrite => !isProtected;

  static Set<String> get inputs =>
      AppSecurity.values
          .where((e) => !e.isProtected)
          .map((e) => e.name)
          .toSet();
}

class FSS {
  FSS._();

  static FSS? _instance;
  static FSS get instance => _instance ??= FSS._();

  static final List<Completer<void>> _queue = [];

  static String get _access => AppSecurity.access.name;
  static String get _refresh => AppSecurity.refresh.name;

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      migrateOnAlgorithmChange: true,
      migrateWithBackup: true,
    ),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  Future<String?> get refreshToken =>
      _execute(() => _storage.read(key: _refresh));

  Future<String> get getEncryptionKey => _getOrInitSecureData(
    AppSecurity.encrypt,
    (str) => str,
    () => _generateSecureRandomKey(),
  );

  Future<String> get getDevice async {
    final stored = await _storage.read(key: AppSecurity.device.name);
    if (stored != null) return stored;
    final device =
        await UniqueDeviceIdentifier.getUniqueIdentifier() ??
        _generateSecureRandomKey();
    await _storage.write(key: AppSecurity.device.name, value: device);
    return device;
  }

  Future<T> _execute<T>(Future<T> Function() action, {int retryCount = 0}) =>
      _enqueue(() => _runWithRetry(action, retryCount: retryCount));

  /// 파이프라인: 선입선출(FIFO) 완벽 보장
  Future<T> _enqueue<T>(Future<T> Function() action) async {
    final completer = Completer<void>();
    final previous = _queue.isNotEmpty ? _queue.last : null;
    _queue.add(completer);
    if (previous != null) await previous.future;
    try {
      return await action();
    } finally {
      completer.complete();
      _queue.remove(completer);
    }
  }

  /// 재시도 엔진: 지수 백오프 기반 최대 retryCount만큼 시도
  Future<T> _runWithRetry<T>(
    Future<T> Function() action, {
    int retryCount = 0,
    Duration initialDelay = const Duration(milliseconds: 200),
  }) async {
    int attempts = 0;
    while (true) {
      try {
        return await action();
      } catch (e) {
        if (attempts >= retryCount) rethrow;
        attempts++;
        await Future.delayed(initialDelay * (1 << (attempts - 1)));
      }
    }
  }

  Future<T> _getOrInitSecureData<T>(
    AppSecurity key,
    T Function(String) decoder,
    String Function() generator,
  ) async {
    return _execute(() async {
      String? storedData = await _storage.read(key: key.name);
      if (storedData != null) return decoder(storedData);
      String newData = generator();
      await _storage.write(key: key.name, value: newData);
      return decoder(newData);
    });
  }

  /// 모든 저장이 성공한 후에 access를 변경하여 Stream에 변경사항을 알립니다.
  Future<void> saveAll({
    required String access,
    required String refresh,
  }) async {
    await _storage.write(key: _refresh, value: refresh);
    await _storage.write(key: _access, value: access);
  }

  Future<void> clear() async {
    await _execute(() async {
      await _storage.delete(key: _access);
      await _storage.delete(key: _refresh);
      await _storage.delete(key: AppSecurity.encrypt.name);
    }, retryCount: 2);
  }

  Future<Map<String, String>> getUserProperty() async {
    final deviceKey = AppSecurity.device.name;
    final data = await _storage.readAll();
    final storageKeys = data.keys.toSet();
    if (data[deviceKey] == null) {
      data[deviceKey] = await getDevice;
    }
    if (storageKeys.containsAll(AppSecurity.inputs))
      return Map<String, String>.from(data)
        ..removeWhere((k, _) => AppSecurity.values.byName(k).hidden);
    if (storageKeys.contains(_access)) await clear();
    return Map<String, String>.from({
      if (storageKeys.contains(deviceKey))
        AppSecurity.device.name: data[AppSecurity.device.name],
    });
  }

  Future<({String? device, String? acc})> get properties async =>
      await getUserProperty().then(
        (e) => (device: e[AppSecurity.device.name], acc: e[_access]),
      );

  static String _generateSecureRandomKey() {
    final random = Random.secure();
    final values = List<int>.generate(32, (_) => random.nextInt(256));
    return base64Url.encode(values).replaceAll('=', '');
  }

  static Map<String, dynamic> _decodeJwtPayload(String token) {
    final parts = token.split('.');
    if (parts.length != 3) {
      throw const FormatException('Invalid JWT');
    }

    final payload = base64Url.normalize(parts[1]);
    final decoded = jsonDecode(utf8.decode(base64Url.decode(payload)));

    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid JWT payload');
    }

    return decoded;
  }

  String? decodeUserId(String token) {
    try {
      final payload = _decodeJwtPayload(token);
      return payload['pk'] as String?;
    } catch (_) {
      return null;
    }
  }
}
