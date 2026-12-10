import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:medea/core/config/config_repository.dart';
import 'package:medea/core/config/s3_config.dart';
import 'package:medea/features/setup/setup_screen.dart';

class _FakeConfigRepository extends ConfigRepository {
  @override
  Future<S3Config?> load() async => null;

  @override
  Future<void> save(S3Config config) async {}
}

void main() {
  testWidgets('Setup screen renders the connection form', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: SetupScreen(repository: _FakeConfigRepository())),
    );
    await tester.pump();

    expect(find.text('Medea Setup'), findsOneWidget);
    expect(find.text('Endpoint URL'), findsOneWidget);
    expect(find.text('Bucket Name'), findsOneWidget);
    expect(find.text('Region'), findsOneWidget);
    expect(find.text('Access Key ID'), findsOneWidget);
    expect(find.text('Secret Access Key'), findsOneWidget);
    expect(find.text('Test Connection'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
  });
}
