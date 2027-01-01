import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';
import 'package:rxflare/rxflare.dart';

import '../screens/chat_page.dart';

const MethodChannel _windowFrameChannel = MethodChannel('gim/window_frame');
const EventChannel _systemColorChannel = EventChannel('gim/system_color');


/// Shared desktop chrome color used by the title bar and navigation rail.
class DesktopWindowTheme {
  static final backgroundColor = const Color(0xFFE7E7E7).rx;

  /// Keep these linked surfaces exclusive to the Windows desktop experience.
  static bool get isWindowsDesktop =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// A subtle tint keeps the conversation list coordinated with the title bar.
  static Color get conversationPanelColor =>
      Color.lerp(Colors.white, backgroundColor.value, 0.12)!;

  /// The message canvas uses a slightly stronger tint to preserve visual hierarchy.
  static Color get conversationContentColor =>
      Color.lerp(const Color(0xFFF4F6F8), backgroundColor.value, 0.18)!;

  /// Selection color stays visually distinct from every title-bar palette choice.
  static Color get selectedItemColor =>
      backgroundColor.value.computeLuminance() > 0.45
          ? const Color(0xFFD9F2E4)
          : const Color(0xFF526D82);

  static const List<Color> palette = [
    Color(0xFFE7E7E7), Color(0xFFF1F1F1), Color(0xFFDCE6F1),
    Color(0xFFDCEDE5), Color(0xFFF4E4D7), Color(0xFFE9DFF2),
    Color(0xFF263238), Color(0xFF34495E),
  ];
}

/// Unified frameless window shell for Windows, macOS and Linux.
class DesktopWindowShell extends StatefulWidget {
  const DesktopWindowShell({super.key});

  @override
  State<DesktopWindowShell> createState() => _DesktopWindowShellState();
}

class _DesktopWindowShellState extends State<DesktopWindowShell> {
  Window? _window;
  ListenerId? _windowListener;
  StreamSubscription<dynamic>? _systemColorSubscription;
  final _isMaximized = false.rx;

  bool get _isDesktop {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux;
  }

  @override
  void initState() {
    super.initState();
    if (!_isDesktop) return;

    _window = WindowManager.instance.getCurrent();
    final window = _window;
    if (window == null) return;

    _isMaximized.value = window.isMaximized;
    _windowListener = window.addListener(_handleWindowEvent);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      unawaited(_updateNativeBorderColor(DesktopWindowTheme.backgroundColor.value));
      _systemColorSubscription = _systemColorChannel
          .receiveBroadcastStream()
          .listen(_handleSystemColorChanged, onError: (Object error) {
        debugPrint('Unable to receive Windows accent color changes: $error');
      });
    }
  }

  void _handleSystemColorChanged(dynamic value) {
    if (value is! int) return;
    final color = Color(value);
    DesktopWindowTheme.backgroundColor.value = color;
    unawaited(_updateNativeBorderColor(color));
  }

  void _handleWindowEvent(WindowEvent event) {
    if (event is WindowMaximizedEvent || event is WindowRestoredEvent) {
      if (!mounted || _window == null) return;
      final maximized = _window!.isMaximized;
      if (maximized != _isMaximized.value) {
        _isMaximized.value = maximized;
      }
    }
  }

  @override
  void dispose() {
    unawaited(_systemColorSubscription?.cancel());
    final window = _window;
    final listener = _windowListener;
    if (window != null && listener != null) {
      window.removeListener(listener);
    }
    _isMaximized.dispose();
    super.dispose();
  }

  Future<void> _updateNativeBorderColor(Color color) async {
    try {
      await _windowFrameChannel.invokeMethod<void>(
        'setBorderColor',
        color.toARGB32(),
      );
    } on PlatformException catch (error) {
      debugPrint('Unable to update native window border color: ${error.message}');
    } on MissingPluginException catch (error) {
      debugPrint('Native window border channel is unavailable: $error');
    }
  }

  void _toggleMaximize() {
    final window = _window;
    if (window == null) return;
    if (window.isMaximized) {
      window.unmaximize();
    } else {
      window.maximize();
    }
    _isMaximized.value = window.isMaximized;
  }

  @override
  Widget build(BuildContext context) {
    final content = !_isDesktop || _window == null
        ? const ChatPage()
        : Obx(() => ColoredBox(
              color: DesktopWindowTheme.backgroundColor.value,
              child: DragToResizeArea(
                resizeEdgeSize: 7,
                child: Column(
                  children: [
                    _buildTitleBar(),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: const ChatPage(),
                      ),
                    ),
                  ],
                ),
              ),
            ));
    return content;
  }

  /// 色板菜单底色 = 当前选中的标题栏颜色（半透明先垫白），和标题栏同色系。
  Color get _paletteSurface =>
      Color.alphaBlend(DesktopWindowTheme.backgroundColor.value, Colors.white);

  /// 菜单文字 / 图标 / 对勾的颜色：按底色亮度取反色，深色系也不会深底深字。
  Color get _paletteForeground =>
      _paletteSurface.computeLuminance() > 0.45
          ? const Color(0xFF202124)
          : const Color(0xFFF2F2F2);

  /// 菜单和标题栏同色，靠一条极细描边区分浮层边界。
  ShapeBorder get _paletteShape => RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: _paletteSurface.computeLuminance() > 0.45
              ? const Color(0x1A000000)
              : const Color(0x24FFFFFF),
        ),
      );

  Widget _buildTitleBar() {
    final window = _window!;
    return Obx(() => Container(
        height: 42,
        color: DesktopWindowTheme.backgroundColor.value,
        child: Row(
          children: [
            Expanded(
              child: Listener(
                onPointerDown: (event) {
                  if (event.kind == PointerDeviceKind.mouse &&
                      event.buttons == kPrimaryMouseButton) {
                    window.startDragging();
                  }
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: window.performTitleBarDoubleClick,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
            PopupMenuButton<Color>(
              tooltip: '标题栏颜色',
              // 菜单底色跟随当前选中的标题栏颜色，不再吃默认主题的深色底。
              color: _paletteSurface,
              elevation: 10,
              shape: _paletteShape,
              icon: Icon(
                Icons.palette_outlined,
                size: 18,
                color: _paletteForeground,
              ),
              onSelected: (color) {
                DesktopWindowTheme.backgroundColor.value = color;
                if (defaultTargetPlatform == TargetPlatform.windows) {
                  unawaited(_updateNativeBorderColor(color));
                }
              },
              itemBuilder: (context) => [
                for (final color in DesktopWindowTheme.palette)
                  PopupMenuItem<Color>(
                    value: color,
                    child: Row(
                      children: [
                        // 色块自带描边，浅色块落在浅底菜单上也不会糊成一片。
                        Container(
                          width: 18,
                          height: 18,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color:
                                  _paletteForeground.withValues(alpha: 0.28),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          _colorLabel(color),
                          style: TextStyle(
                            fontSize: 13,
                            color: _paletteForeground,
                          ),
                        ),
                        if (DesktopWindowTheme.backgroundColor.value == color) ...[
                          const Spacer(),
                          Icon(
                            Icons.check,
                            size: 16,
                            color: _paletteForeground,
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
            _WindowControlButton(tooltip: '最小化', icon: Icons.minimize_rounded, onPressed: window.minimize),
            _WindowControlButton(
              tooltip: _isMaximized.value ? '还原' : '最大化',
              icon: _isMaximized.value ? Icons.filter_none_rounded : Icons.crop_square_rounded,
              onPressed: _toggleMaximize,
            ),
            _WindowControlButton(tooltip: '关闭', icon: Icons.close_rounded, isClose: true, onPressed: window.close),
          ],
        ),
      ),
    );
  }

  String _colorLabel(Color color) =>
      '#${color.value.toRadixString(16).substring(2).toUpperCase()}';
}

class _WindowControlButton extends StatelessWidget {
  const _WindowControlButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.isClose = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool isClose;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 46,
      height: 42,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.zero,
            onTap: onPressed,
            hoverColor: isClose
                ? const Color(0xFFE81123)
                : const Color(0x1A000000),
            child: Center(
              child: Icon(
                icon,
                size: 17,
                color: DesktopWindowTheme.backgroundColor.value
                            .computeLuminance() > 0.45
                    ? const Color(0xFF596273)
                    : const Color(0xFFF2F2F2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
//（注：内容由AI生成）
