import 'package:crossonic/data/repositories/keyvalue/key_value_repository.dart';
import 'package:crossonic/data/repositories/settings/prefetch.dart';
import 'package:crossonic/data/repositories/settings/settings_repository.dart';
import 'package:crossonic/ui/settings/pages/prefetch_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class _MockSettingsRepository extends Mock implements SettingsRepository {}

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
  testWidgets(
    'shows 5 songs and a 2048 MB cache when prefetching is enabled',
    (tester) async {
      final settings = _MockSettingsRepository();
      final prefetch = PrefetchSettings(
        keyValueRepository: _FakeKeyValue(),
      );
      when(() => settings.prefetch).thenReturn(prefetch);

      await tester.pumpWidget(
        Provider<SettingsRepository>.value(
          value: settings,
          child: const MaterialApp(home: PrefetchPage()),
        ),
      );

      expect(find.text('Number of songs to prefetch'), findsNothing);
      expect(find.text('Maximum cache size (MB)'), findsOneWidget);

      await tester.tap(find.text('Enable prefetching'));
      await tester.pumpAndSettle();

      final inputValues = tester
          .widgetList<EditableText>(find.byType(EditableText))
          .map((field) => field.controller.text)
          .toList();

      expect(inputValues, ['2048', '5']);
    },
  );
}
