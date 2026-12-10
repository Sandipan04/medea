import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'features/setup/setup_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  // Keep image memory predictable on low-RAM devices (global 50 MB budget).
  PaintingBinding.instance.imageCache.maximumSizeBytes = 50 << 20;

  runApp(const MedeaApp());
}

class MedeaApp extends StatelessWidget {
  const MedeaApp({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFFE50914),
      brightness: Brightness.dark,
    );

    return MaterialApp(
      title: 'Medea',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: const Color(0xFF0B0B0F),
        inputDecorationTheme: const InputDecorationTheme(
          filled: true,
          fillColor: Color(0xFF15151C),
          border: OutlineInputBorder(),
        ),
      ),
      home: const SetupScreen(),
    );
  }
}
