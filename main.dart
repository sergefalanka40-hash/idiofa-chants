import 'package:flutter/material.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'db.dart';
import 'screens/home.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'cd.idiofa.chante.audio',
    androidNotificationChannelName: 'Lecture des chants',
    androidNotificationOngoing: true,
  );
  await Library.instance.open();
  final prefs = await SharedPreferences.getInstance();
  themeMode.value = ThemeMode.values[prefs.getInt('themeMode') ?? 0];
  themeIndex.value = (prefs.getInt('theme') ?? 0).clamp(0, appThemes.length - 1);
  runApp(const IdiofaApp());
}

class IdiofaApp extends StatelessWidget {
  const IdiofaApp({super.key});

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b, int index) {
      final (_, main, accent) = appThemes[index];
      final colors =
          ColorScheme.fromSeed(seedColor: main, brightness: b, tertiary: accent);
      final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
      return ThemeData(
        useMaterial3: true,
        colorScheme: colors,
        appBarTheme: AppBarTheme(
          backgroundColor: main,
          foregroundColor: Colors.white,
          centerTitle: true,
        ),
        cardTheme: CardThemeData(elevation: 2, shape: shape, clipBehavior: Clip.antiAlias),
        inputDecorationTheme: const InputDecorationTheme(filled: true),
      );
    }

    return ListenableBuilder(
      listenable: Listenable.merge([themeIndex, themeMode]),
      builder: (context, _) => MaterialApp(
        themeMode: themeMode.value,
        title: 'Idiofa-Chante',
        debugShowCheckedModeBanner: false,
        theme: theme(Brightness.light, themeIndex.value),
        darkTheme: theme(Brightness.dark, themeIndex.value),
        home: const HomeScreen(),
      ),
    );
  }
}
