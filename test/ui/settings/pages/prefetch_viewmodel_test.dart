import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/settings/prefetch.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/ui/settings/pages/prefetch_viewmodel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockSettingsRepository extends Mock implements SettingsRepository {}

class _FakeKeyValue extends Fake implements KeyValueRepository {
  final Map<String, Object> values = {};

  @override
  Future<void> store<T>(String key, T value) async {
    values[key] = value as Object;
  }

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }

  @override
  Future<bool?> loadBool(String key) async => values[key] as bool?;

  @override
  Future<int?> loadInt(String key) async => values[key] as int?;

  @override
  Future<String?> loadString(String key) async => values[key] as String?;
}

void main() {
  late MockSettingsRepository settings;
  late PrefetchSettings prefetch;
  late _FakeKeyValue keyValue;

  setUp(() {
    settings = MockSettingsRepository();
    keyValue = _FakeKeyValue();
    prefetch = PrefetchSettings(keyValueRepository: keyValue);
    when(() => settings.prefetch).thenReturn(prefetch);
  });

  PrefetchViewModel buildViewModel() => PrefetchViewModel(settings: settings);

  group('stored settings migration', () {
    test('repairs cache size accidentally stored as track count', () async {
      keyValue.values['prefetch.count'] = 2048;
      keyValue.values['prefetch.cache_size_mb'] = 2048;

      await prefetch.load();

      expect(prefetch.count, 5);
      expect(keyValue.values['prefetch.count'], 5);
      expect(prefetch.cacheSizeMb, 2048);
    });

    test('preserves a valid custom track count', () async {
      keyValue.values['prefetch.count'] = 12;

      await prefetch.load();

      expect(prefetch.count, 12);
      expect(keyValue.values['prefetch.count'], 12);
    });

    test('repairs invalid track count even when cache size was customized', () async {
      keyValue.values['prefetch.count'] = 2048;
      keyValue.values['prefetch.cache_size_mb'] = 4096;

      await prefetch.load();

      expect(prefetch.count, PrefetchSettings.countDefault);
      expect(keyValue.values['prefetch.count'], PrefetchSettings.countDefault);
      expect(prefetch.cacheSizeMb, 4096);
    });
  });

  group('constructor', () {
    test('reads enabled and count from settings', () {
      final vm = buildViewModel();
      expect(vm.enabled, prefetch.enabled);
      expect(vm.count, prefetch.count);
      vm.dispose();
    });

    test('minCount matches PrefetchSettings.countMin', () {
      final vm = buildViewModel();
      expect(vm.minCount, PrefetchSettings.countMin);
      vm.dispose();
    });
  });

  group('settings notification', () {
    test('settings change re-reads and notifies', () {
      final vm = buildViewModel();
      var notifications = 0;
      vm.addListener(() => notifications++);

      prefetch.enabled = true;

      expect(vm.enabled, isTrue);
      expect(notifications, greaterThanOrEqualTo(1));
      vm.dispose();
    });
  });

  group('enabled setter', () {
    test('true sets prefetch.enabled = true', () {
      final vm = buildViewModel();
      vm.enabled = true;
      expect(prefetch.enabled, isTrue);
      vm.dispose();
    });

    test('false calls prefetch.reset() resetting to default', () {
      prefetch.enabled = true;
      final vm = buildViewModel();

      vm.enabled = false;

      expect(prefetch.enabled, isFalse);
      vm.dispose();
    });

    test('repairs cache size accidentally stored as track count on page open', () {
      prefetch.count = 2048;
      prefetch.cacheSizeMb = 2048;

      final vm = buildViewModel();

      expect(vm.count, 5);
      expect(prefetch.count, 5);
      vm.dispose();
    });
  });

  group('count setter', () {
    test('delegates to prefetch.count', () {
      final vm = buildViewModel();
      vm.count = 7;
      expect(prefetch.count, 7);
      vm.dispose();
    });
  });

  group('dispose', () {
    test('removes listener so settings changes no longer notify', () {
      final vm = buildViewModel();
      var notifications = 0;
      vm.addListener(() => notifications++);
      vm.dispose();

      prefetch.enabled = true;

      expect(notifications, 0);
    });
  });
}