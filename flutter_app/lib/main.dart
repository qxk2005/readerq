import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'state/app_providers.dart';
import 'theme/reader_theme.dart';
import 'ui/shell/adaptive_workspace_shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Enable full-bleed Edge-to-Edge for Android 15 (OPPO ColorOS 15), Foldable & iOS
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  runApp(
    const ProviderScope(
      child: ReaderQApp(),
    ),
  );
}

class ReaderQApp extends ConsumerWidget {
  const ReaderQApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(carPlayBridgeProvider);
    final palette = ref.watch(paletteProvider);

    return ShadApp(
      title: 'ReaderQ',
      debugShowCheckedModeBanner: false,
      themeMode: palette.isDark ? ThemeMode.dark : ThemeMode.light,
      theme: palette.toShadTheme(),
      darkTheme: palette.toShadTheme(),
      materialThemeBuilder: (context, _) => palette.toMaterialTheme(),
      navigatorObservers: [workspaceRouteObserver],
      scrollBehavior: const AdaptivePlatformScrollBehavior(),
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      home: const ScaffoldMessenger(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          resizeToAvoidBottomInset: false,
          body: AdaptiveWorkspaceShell(),
        ),
      ),
    );
  }
}
