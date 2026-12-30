import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rxflare/rxflare.dart';

import 'app_theme_controller.dart';

/// 主题翻译层：模式 + 系统亮度 → ThemeData。纯逻辑，可单测。
class AppThemes {
  AppThemes._();

  static final Map<String, ThemeData> _cache = {};

  static Brightness resolveBrightness(ThemeMode mode, Brightness platform) =>
      switch (mode) {
        ThemeMode.light => Brightness.light,
        ThemeMode.dark => Brightness.dark,
        ThemeMode.system => platform,
      };

  static ThemeData of(
    ThemeMode mode, {
    required Brightness platformBrightness,
    required bool isIOS,
  }) {
    final brightness = resolveBrightness(mode, platformBrightness);
    final key = '${brightness.name}|$isIOS';
    return _cache.putIfAbsent(key, () => build(brightness, isIOS));
  }

  static ThemeData build(Brightness brightness, bool isIOS) {
    const green = Color(0xFF07C160);
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: green,
      brightness: brightness,
      primary: green,
      surface: dark ? const Color(0xFF1F1F1F) : const Color(0xFFFAFBFC),
    );
    final border = dark ? const Color(0xFF414141) : const Color(0xFFE4E8EE);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: dark
          ? const Color(0xFF111111)
          : const Color(0xFFF4F6F8),
      dialogBackgroundColor: dark
          ? const Color(0xFF242424)
          : const Color(0xFFFFFFFF),
      dialogTheme: DialogThemeData(
        backgroundColor: dark ? const Color(0xFF242424) : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        titleTextStyle: TextStyle(
          color: dark ? const Color(0xFFF2F2F2) : const Color(0xFF202632),
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
        contentTextStyle: TextStyle(
          color: dark ? const Color(0xFFE0E0E0) : const Color(0xFF333333),
          fontSize: 14,
          height: 1.45,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: dark ? const Color(0xFF242424) : Colors.white,
        modalBackgroundColor: dark ? const Color(0xFF242424) : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: dark
            ? const Color(0xFF202020)
            : const Color(0xFFFAFBFC),
        foregroundColor: dark
            ? const Color(0xFFF2F2F2)
            : const Color(0xFF202632),
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      dividerColor: dark ? const Color(0xFF303030) : const Color(0xFFE7EAF0),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? const Color(0xFF2A2A2A) : Colors.white,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: green, width: 1.4),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: green,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      cardTheme: CardThemeData(
        color: dark ? const Color(0xFF242424) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(isIOS ? 16 : 12),
        ),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: dark ? const Color(0xFF202020) : Colors.white,
        selectedItemColor: green,
        unselectedItemColor: dark
            ? const Color(0xFF999999)
            : const Color(0xFF777777),
      ),
    );
  }
}

/// 全局主题监听层：只有 Theme 这一层会随主题变化重建。
class AppThemeScope extends StatelessWidget {
  const AppThemeScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
    final isDesktop = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.linux);
    // 桌面端固定使用独立深色主题，不订阅移动端外观偏好。
    // Android / iOS 继续响应用户选择和系统亮度。
    final platformBrightness = MediaQuery.of(context).platformBrightness;

    return Rx(() {
      final mode = isDesktop ? ThemeMode.dark : AppThemeController.mode;
      final theme = AppThemes.of(
        mode,
        platformBrightness: platformBrightness,
        isIOS: isIOS,
      );
      return Theme(data: theme, child: child);
    });
  }
}
