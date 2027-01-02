import 'package:layerx/layerx.dart';
import 'package:flutter/foundation.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';
import 'package:http/http.dart' as http;
import 'package:rxflare/rxflare.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/app_config.dart';
import '../core/app_theme_controller.dart';
import '../models/chat_message.dart';
import '../controllers/chat_controller.dart';
import '../routes/app_route_paths.dart';
import 'mobile_contact_profile_page.dart';
import '../services/webrtc_call_service.dart';
import '../widgets/desktop_window_shell.dart';
import '../utils/file_download_helper.dart';

/// 微信桌面端没有自带字体文件，用的是系统本身的中文字体：
/// macOS 苹方、Windows 微软雅黑、Linux Noto Sans CJK。
/// 下面这条回退链保证缺字时也能落到合适的中文字体，不会出现方框/粗细不一。
const List<String> _weChatFontFallback = <String>[
  'PingFang SC',
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'Noto Sans CJK SC',
  'Source Han Sans SC',
  'WenQuanYi Micro Hei',
];

class _MobileSwipeDelete extends StatefulWidget {
  const _MobileSwipeDelete({
    super.key,
    required this.onDelete,
    required this.child,
    this.enabled = true,
  });

  final VoidCallback onDelete;
  final Widget child;
  final bool enabled;

  @override
  State<_MobileSwipeDelete> createState() => _MobileSwipeDeleteState();
}

class _MobileSwipeDeleteState extends State<_MobileSwipeDelete> {
  static const double _deleteWidth = 76;
  double _offset = 0;
  double _dragStartOffset = 0;
  double _dragDistance = 0;

  void _onDragStart(DragStartDetails details) {
    _dragStartOffset = _offset;
    _dragDistance = 0;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    _dragDistance += details.delta.dx;
    setState(() {
      _offset = (_dragStartOffset + _dragDistance)
          .clamp(-_deleteWidth, 0)
          .toDouble();
    });
  }

  void _onDragEnd(DragEndDetails details, double tileWidth) {
    final wasOpen = _dragStartOffset < 0;
    final shouldOpen = wasOpen
        ? _dragDistance < 30
        : -_dragDistance >= tileWidth * 0.3;
    setState(() => _offset = shouldOpen ? -_deleteWidth : 0);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return LayoutBuilder(
      builder: (context, constraints) {
        return ClipRect(
          child: Stack(
            children: [
              Positioned.fill(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    width: _deleteWidth,
                    child: Material(
                      color: const Color(0xFFFA5151),
                      child: InkWell(
                        onTap: widget.onDelete,
                        child: const Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.delete_outline_rounded,
                              color: Colors.white,
                            ),
                            SizedBox(height: 3),
                            Text(
                              '删除',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: _onDragStart,
                onHorizontalDragUpdate: _onDragUpdate,
                onHorizontalDragEnd: (details) =>
                    _onDragEnd(details, constraints.maxWidth),
                child: Transform.translate(
                  offset: Offset(_offset, 0),
                  child: Material(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    child: widget.child,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final chat = ChatController.instance;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _messageScrollController = ScrollController();
  final _conversationScrollController = ScrollController();
  final _contactsScrollController = ScrollController();
  final _contactProfileScrollController = ScrollController();
  final _contactProfileScrollbarHovered = false.rx;
  final _messageScrollbarHovered = false.rx;
  final _conversationScrollbarHovered = false.rx;
  final _contactsScrollbarHovered = false.rx;
  final _desktopGroupInfoOpen = false.rx;
  final _desktopGroupMembersExpanded = false.rx;

  /// 微信式成员管理开关：打开后头像右上角出现红色「－」，点一下即移除该成员。
  final _groupMembersManage = false.rx;
  bool _callWakelockEnabled = false;
  bool _callBackgroundServiceEnabled = false;
  bool _callBackgroundServiceVideo = false;
  final _isInPictureInPicture = false.rx;
  final _isCallMiniaturized = false.rx;
  bool _iosCallPictureInPictureEnabled = false;
  static const MethodChannel _callBackgroundChannel = MethodChannel(
    'groupim/call_background',
  );
  static const MethodChannel _iosCallPipChannel = MethodChannel(
    'groupim/call_pip',
  );
  final _desktopGroupMemberQuery = ''.rx;

  final messageController = TextEditingController();
  /// 记着输入框内容属于哪个会话，切人时用它判断要不要清空。
  String? _composerConversationId;
  final _mobileSearchController = TextEditingController();
  final _mobileSearchQuery = ''.rx;
  final _desktopConversationSearchController = TextEditingController();
  final _desktopConversationSearchQuery = ''.rx;
  final voiceMode = false.rx; // true：显示“按住 说话”
  /// 底部扩展面板（附件宫格 / 表情面板）是否展开
  final _panelOpen = false.rx;
  /// 扩展面板类型：attach 附件 / emoji 表情
  final _panelMode = 'attach'.rx;
  /// 输入框是否有内容（跟随微信：有文字才出发送按钮）
  final _hasText = false.rx;
  final _mobileTab = 0.rx;
  final _desktopTab = 0.rx; // 0：消息，1：通讯录
  final _desktopContactProfileId = RxState<String?>(null);
  final _desktopContactsSection = 'friends'.rx;
  final _mobileConversationOpen = false.rx;
  double _downY = 0;

  bool get _isDesktopPlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);

  /// 宽屏（桌面 / 平板横屏）阈值
  bool get _isWide => MediaQuery.sizeOf(context).width >= 700;

  bool get _isIOS => Theme.of(context).platform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    messageController.addListener(_onComposerChanged);
    Future<void> handlePictureInPictureMode(MethodCall call) async {
      if (call.method != 'onPictureInPictureModeChanged' ||
          !mounted ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        return;
      }
      final arguments = call.arguments;
      final isInPictureInPicture =
          arguments is Map && arguments['isInPictureInPicture'] == true;
      if (_isInPictureInPicture.value != isInPictureInPicture) {
        _isInPictureInPicture.value = isInPictureInPicture;
      }
    }

    _callBackgroundChannel.setMethodCallHandler(handlePictureInPictureMode);
    _iosCallPipChannel.setMethodCallHandler(handlePictureInPictureMode);
  }

  void _minimizeCallToChat() {
    final state = chat.callState.value;
    if (state == 'incoming' || state == 'idle') return;
    final peer = chat.callPeerId.value;
    if (peer.isEmpty) return;
    if (peer == groupPeerId) {
      chat.selectGroup();
    } else {
      chat.selectFriend(peer);
    }
    if (!_isWide) {
      _mobileTab.value = 0;
      _mobileConversationOpen.value = true;
    }
    _isCallMiniaturized.value = true;
  }

  Future<void> _prepareIOSCallPictureInPicture() async {
    if (defaultTargetPlatform != TargetPlatform.iOS ||
        _iosCallPictureInPictureEnabled ||
        chat.callState.value != 'connected' ||
        chat.callMedia.value != 'video')
      return;
    final service = chat.activeCallService;
    final tracks = service?.remoteStream?.getVideoTracks() ?? [];
    if (tracks.isEmpty) return;
    try {
      await _iosCallPipChannel.invokeMethod<void>('start', {
        'trackId': tracks.first.id,
        'remoteName': chat.callPeerId.value,
      });
      _iosCallPictureInPictureEnabled = true;
    } catch (error) {
      debugPrint('Unable to prepare iOS call PiP: $error');
    }
  }

  void _stopIOSCallPictureInPicture() {
    if (!_iosCallPictureInPictureEnabled ||
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    _iosCallPictureInPictureEnabled = false;
    unawaited(
      _iosCallPipChannel.invokeMethod<void>('stop').catchError((error) {
        debugPrint('Unable to stop iOS call PiP: $error');
      }),
    );
  }

  @override
  void dispose() {
    if (_callWakelockEnabled) {
      _callWakelockEnabled = false;
      unawaited(_setCallScreenAwake(false));
    }
    if (_callBackgroundServiceEnabled &&
        defaultTargetPlatform == TargetPlatform.android) {
      _callBackgroundServiceEnabled = false;
      unawaited(_updateCallBackgroundService(false, false));
    }
    _callBackgroundChannel.setMethodCallHandler(null);
    _iosCallPipChannel.setMethodCallHandler(null);
    _mobileSearchQuery.dispose();
    _desktopConversationSearchQuery.dispose();
    voiceMode.dispose();
    _mobileTab.dispose();
    _desktopTab.dispose();
    _desktopContactProfileId.dispose();
    _desktopContactsSection.dispose();
    _mobileConversationOpen.dispose();
    _desktopGroupInfoOpen.dispose();
    _desktopGroupMembersExpanded.dispose();
    _groupMembersManage.dispose();
    _desktopGroupMemberQuery.dispose();
    _isInPictureInPicture.dispose();
    _isCallMiniaturized.dispose();
    _contactProfileScrollbarHovered.dispose();
    _messageScrollbarHovered.dispose();
    _conversationScrollbarHovered.dispose();
    _contactsScrollbarHovered.dispose();
    messageController.removeListener(_onComposerChanged);
    _panelOpen.dispose();
    _panelMode.dispose();
    _hasText.dispose();
    messageController.dispose();
    _mobileSearchController.dispose();
    _desktopConversationSearchController.dispose();
    _messageScrollController.dispose();
    _conversationScrollController.dispose();
    _contactsScrollController.dispose();
    _contactProfileScrollController.dispose();
    super.dispose();
  }

  void _syncCallScreenAwake(bool enabled) {
    if (_callWakelockEnabled == enabled) return;
    _callWakelockEnabled = enabled;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _callWakelockEnabled != enabled) return;
      unawaited(_setCallScreenAwake(enabled));
    });
  }

  Future<void> _setCallScreenAwake(bool enabled) async {
    try {
      await WakelockPlus.toggle(enable: enabled);
      debugPrint('Call screen wakelock: ${enabled ? 'enabled' : 'disabled'}');
    } catch (error) {
      debugPrint('Unable to update call screen wakelock: $error');
    }
  }

  void _syncCallBackgroundService(String state, bool video) {
    if (defaultTargetPlatform != TargetPlatform.android) return;

    // Start only after getUserMedia has completed and the call enters
    // connecting/connected. Android 14 requires camera/microphone access
    // before a matching foreground service can be started.
    final enabled = state == 'connecting' || state == 'connected';
    if (_callBackgroundServiceEnabled == enabled &&
        (!enabled || _callBackgroundServiceVideo == video)) {
      return;
    }

    _callBackgroundServiceEnabled = enabled;
    _callBackgroundServiceVideo = enabled && video;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        _updateCallBackgroundService(
          _callBackgroundServiceEnabled,
          _callBackgroundServiceVideo,
        ),
      );
    });
  }

  Future<void> _updateCallBackgroundService(bool enabled, bool video) async {
    try {
      if (enabled) {
        await _callBackgroundChannel.invokeMethod<void>('startCallService', {
          'video': video,
        });
      } else {
        await _callBackgroundChannel.invokeMethod<void>('stopCallService');
      }
      debugPrint(
        'Android call foreground service: ${enabled ? 'started' : 'stopped'}',
      );
    } catch (error) {
      debugPrint('Unable to update Android call foreground service: $error');
    }
  }

  Future<void> _logout() async {
    await chat.disconnect(clearPersistentSession: true);
    if (mounted) await rxr.off<void>(AppRoutePaths.login);
  }

  Future<void> _showCameraPreview() async {
    if (chat.callState.value != 'idle') {
      LayerX.toast('请先结束当前通话，再测试摄像头', context: context);
      return;
    }

    final service = WebRtcCallService(
      iceServers: const [],
      onError: (error) => debugPrint('摄像头预览错误：$error'),
    );
    var cameras = <MediaDeviceInfo>[];
    String? selectedDeviceId;
    var status = '正在检测摄像头设备...';
    try {
      cameras = await service.detectCameras();
      final selectable = cameras.where((camera) => camera.deviceId.isNotEmpty);
      selectedDeviceId = selectable.isNotEmpty
          ? selectable.first.deviceId
          : null;
      status = cameras.isEmpty
          ? '没有检测到摄像头。请检查 Windows 摄像头权限、设备管理器和摄像头连接。'
          : '检测到 ${cameras.length} 个摄像头，请选择设备后启动预览。';
      if (!mounted) return;

      await LayerX.custom<void>(
        Builder(
          builder: (dialogContext) => StatefulBuilder(
            builder: (context, setDialogState) {
              final cameraItems = <DropdownMenuItem<String>>[
                const DropdownMenuItem(value: '', child: Text('系统默认摄像头')),
                for (var i = 0; i < cameras.length; i++)
                  if (cameras[i].deviceId.isNotEmpty)
                    DropdownMenuItem(
                      value: cameras[i].deviceId,
                      child: Text(
                        cameras[i].label.trim().isEmpty
                            ? '摄像头 ${i + 1}'
                            : cameras[i].label,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
              ];
              final selected = selectedDeviceId ?? '';
              return Material(
                color: DesktopWindowTheme.isWindowsDesktop
                    ? DesktopWindowTheme.conversationContentColor
                    : Theme.of(context).dialogBackgroundColor,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: 560,
                    maxHeight: 760,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Row(
                          children: [
                            Icon(
                              Icons.videocam_rounded,
                              color: Color(0xFF07C160),
                            ),
                            SizedBox(width: 8),
                            Text('摄像头设备检测'),
                          ],
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          width: 520,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  const Expanded(child: Text('选择摄像头设备')),
                                  IconButton(
                                    tooltip: '重新检测设备',
                                    onPressed: () async {
                                      setDialogState(
                                        () => status = '正在重新检测...',
                                      );
                                      try {
                                        final found = await service
                                            .detectCameras();
                                        setDialogState(() {
                                          cameras = found;
                                          final ids = found
                                              .map((camera) => camera.deviceId)
                                              .where((id) => id.isNotEmpty);
                                          selectedDeviceId = ids.isNotEmpty
                                              ? ids.first
                                              : null;
                                          status = found.isEmpty
                                              ? '没有检测到摄像头。检查设备管理器和 Windows 隐私权限。'
                                              : '重新检测完成：${found.length} 个摄像头。';
                                        });
                                      } catch (error) {
                                        setDialogState(
                                          () => status = '设备检测失败：$error',
                                        );
                                      }
                                    },
                                    icon: const Icon(Icons.refresh_rounded),
                                  ),
                                ],
                              ),
                              DropdownButtonFormField<String>(
                                initialValue: selected,
                                isExpanded: true,
                                items: cameraItems,
                                onChanged: (value) => setDialogState(() {
                                  selectedDeviceId =
                                      value == null || value.isEmpty
                                      ? null
                                      : value;
                                }),
                                decoration: const InputDecoration(
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Container(
                                height: 280,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF15191F),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: service.localStream != null
                                    ? RTCVideoView(
                                        service.localRenderer,
                                        mirror: true,
                                        objectFit: RTCVideoViewObjectFit
                                            .RTCVideoViewObjectFitContain,
                                      )
                                    : const Center(
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.videocam_off_outlined,
                                              color: Colors.white70,
                                              size: 44,
                                            ),
                                            SizedBox(height: 10),
                                            Text(
                                              '尚未启动摄像头',
                                              style: TextStyle(
                                                color: Colors.white70,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                status,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            TextButton(
                              onPressed: () async {
                                try {
                                  chat.setPreferredCameraDevice(
                                    selectedDeviceId,
                                  );
                                  await service.stopPreview();
                                  await service.startPreview(
                                    deviceId: selectedDeviceId,
                                  );
                                  setDialogState(
                                    () => status = '摄像头已启动，正在显示实时画面。',
                                  );
                                } catch (error) {
                                  setDialogState(() => status = '启动失败：$error');
                                }
                              },
                              child: Text(
                                service.localStream == null
                                    ? '启动预览'
                                    : '切换设备并预览',
                              ),
                            ),
                            FilledButton(
                              onPressed: () =>
                                  LayerX.dismiss<void>(dialogContext),
                              child: const Text('关闭'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        barrierDismissible: false,
      );
    } catch (error) {
      if (mounted) {
        LayerX.toast('摄像头检测失败：$error', context: context);
      }
    } finally {
      await service.close();
    }
  }

  void send() {
    chat.sendMessage(messageController.text);
    messageController.clear();
  }

  /// 输入框内容变化时同步 [_hasText]，驱动发送按钮显隐。
  void _onComposerChanged() {
    _hasText.value = messageController.text.trim().isNotEmpty;
  }

  Future<void> _confirmDeleteMessage(ChatMessage message) async {
    final confirmed = await LayerX.confirm(
      '只会从本机聊天记录中删除，不影响对方看到的消息。',
      context: context,
      title: '删除这条消息？',
      yesText: '删除',
      noText: '取消',
      barrierDismissible: true,
    );
    if (confirmed == true) {
      await chat.deleteMessageLocally(message);
    }
  }

  /// 选择聊天对象后，窄屏自动关闭 Drawer
  void _selectAndClose(VoidCallback select) {
    select();
    if (!_isWide) {
      _mobileConversationOpen.value = true;
      _scaffoldKey.currentState?.closeDrawer();
    }
  }

  /// 微信桌面端用的具体字体：就是系统自带的那一款，按平台选。
  /// 返回 null 表示交给系统默认（Web / 移动端与微信的行为一致）。
  String? get _weChatFontFamily {
    switch (defaultTargetPlatform) {
      case TargetPlatform.macOS:
        return 'PingFang SC'; // 苹方，微信 Mac 版用的就是它
      case TargetPlatform.windows:
        return 'Microsoft YaHei UI'; // 微软雅黑 UI，微信 Windows 版用的就是它
      case TargetPlatform.linux:
        return 'Noto Sans CJK SC';
      default:
        return null;
    }
  }

  /// PC 端弹出菜单的配色：底色直接用「颜色标题栏」里选中的那个颜色，
  /// 浅色系（#F7E7E7 / #F1F1F1 / #DCE6F1 / #DCEDE5 / #F4E4D7 / #E9DFF2）配深色文字，
  /// 深色系（#263238 / #34495E）配浅色文字。
  /// 移动端返回 null —— copyWith 会保留原主题的菜单配色，移动端一点不动。
  PopupMenuThemeData? _desktopPopupMenuTheme(Color palette) {
    if (!DesktopWindowTheme.isWindowsDesktop) return null;
    // 半透明 / 未上色时先垫到白底上，避免菜单看不清，也避免亮度误判。
    return PopupMenuThemeData(
      color: Color.alphaBlend(palette, Colors.white),
      textStyle: TextStyle(
        fontSize: 14,
        color: _menuForeground,
        fontFamily: _weChatFontFamily,
        fontFamilyFallback: _weChatFontFallback,
      ),
      shape: _menuShape,
      elevation: 10,
    );
  }

  /// 菜单图标颜色：和菜单底色配套，否则会继承深色主题的浅色图标看不清。
  /// PC 端弹出菜单的底色 = 颜色标题栏里选中的颜色（半透明则先垫白）。
  /// 移动端不用这套，保持原样。
  Color get _menuBackground =>
      Color.alphaBlend(DesktopWindowTheme.backgroundColor.value, Colors.white);

  /// 菜单文字 / 图标颜色：按底色亮度取对比色，保证任何时候都看得清。
  Color get _menuForeground =>
      _menuBackground.computeLuminance() > 0.45
          ? const Color(0xFF202124)
          : const Color(0xFFF2F2F2);

  /// 菜单底色偏亮时用深一点的描边，偏暗时用浅一点的，保证浮层有边界。
  ShapeBorder get _menuShape => RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(8),
    side: BorderSide(
      color: _menuBackground.computeLuminance() > 0.45
          ? const Color(0x1A000000)
          : const Color(0x24FFFFFF),
    ),
  );

  /// PC 端菜单文字样式：颜色跟着菜单底色算，任何时候都保证对比度。
  TextStyle get _menuTextStyle => TextStyle(
    fontSize: 13.5,
    color: _menuForeground,
    fontFamily: _weChatFontFamily,
    fontFamilyFallback: _weChatFontFallback,
  );

  /// PC 端菜单项：图标和文字都用显式颜色。
  /// 只靠 popupMenuTheme.textStyle 不够稳 —— 菜单是在 Overlay 里构建的，
  /// 一旦有外层的 DefaultTextStyle / IconTheme 抢先生效，字就会变成浅色看不清。
  Widget _desktopMenuItem(IconData icon, String label) {
    final fg = _menuForeground;
    return Row(
      children: [
        Icon(icon, size: 18, color: fg),
        const SizedBox(width: 10),
        Text(label, style: _menuTextStyle),
      ],
    );
  }

  /// 微信桌面端的文字刻度：正文 14、次要 12、面板标题 16~17、大标题 18。
  /// 字体按平台选系统字体（等同微信），字重和颜色继承原主题（跟着系统深浅色走）。
  TextTheme _withWeChatTypeScale(TextTheme base) {
    TextStyle? s(TextStyle? style, double size) => style?.copyWith(
      fontSize: size,
      fontFamily: _weChatFontFamily,
      fontFamilyFallback: _weChatFontFallback,
    );

    return base.copyWith(
      displayLarge: s(base.displayLarge, 32),
      displayMedium: s(base.displayMedium, 28),
      displaySmall: s(base.displaySmall, 24),
      headlineLarge: s(base.headlineLarge, 22),
      headlineMedium: s(base.headlineMedium, 20),
      headlineSmall: s(base.headlineSmall, 18),
      titleLarge: s(base.titleLarge, 17),
      titleMedium: s(base.titleMedium, 16),
      titleSmall: s(base.titleSmall, 14),
      bodyLarge: s(base.bodyLarge, 14),
      bodyMedium: s(base.bodyMedium, 14),
      bodySmall: s(base.bodySmall, 12),
      labelLarge: s(base.labelLarge, 14),
      labelMedium: s(base.labelMedium, 12),
      labelSmall: s(base.labelSmall, 11),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 整页文字统一到微信桌面端的字号 / 字体刻度（只改字号与字体，颜色仍跟随主题）
    // 用 Obx 订阅「颜色标题栏」的选择，换颜色时弹出菜单配色立刻跟着变。
    return Obx(() {
      final palette = DesktopWindowTheme.backgroundColor.value;
      return Theme(
        data: theme.copyWith(
          textTheme: _withWeChatTypeScale(theme.textTheme),
          popupMenuTheme: _desktopPopupMenuTheme(palette),
        ),
        child: Stack(children: [
          Scaffold(
            key: _scaffoldKey,
            backgroundColor: _isWide
                ? Colors.transparent
                : Theme.of(context).scaffoldBackgroundColor,
            appBar: _isWide
                ? null
                : PreferredSize(
                    preferredSize: const Size.fromHeight(kToolbarHeight),
                    child: Rx(
                      () => AppBar(
                        backgroundColor: Theme.of(context)
                            .appBarTheme
                            .backgroundColor,
                        foregroundColor: Theme.of(context)
                            .appBarTheme
                            .foregroundColor,
                        elevation: 0,
                        scrolledUnderElevation: 0,
                        title: Text(
                          _mobileConversationOpen.value
                              ? _mobileChatTitle()
                              : const ['消息', '通讯录', '发现', '我'][_mobileTab.value],
                          style: _mobileConversationOpen.value
                              ? const TextStyle(
                                  color: Color(0xFF202124),
                                  fontSize: 17,
                                  fontWeight: FontWeight.w600,
                                )
                              : const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w600,
                                ),
                        ),
                        leading: _mobileConversationOpen.value
                            ? IconButton(
                                tooltip: '返回会话列表',
                                icon: const Icon(Icons.arrow_back),
                                onPressed: () =>
                                    _mobileConversationOpen.value = false,
                              )
                            : null,
                        actions: [
                          if (!_mobileConversationOpen.value &&
                              _mobileTab.value == 0)
                            PopupMenuButton<String>(
                              tooltip: '更多',
                              icon: const Icon(Icons.add_circle_outline_rounded),
                              onSelected: (action) {
                                if (action == 'friend') {
                                  _showAddFriendDialog();
                                } else if (action == 'group') {
                                  _showCreateGroupDialog();
                                } else if (action == 'refresh') {
                                  chat.requestOnlineList();
                                }
                              },
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  value: 'friend',
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.person_add_alt_1,
                                      ),
                                      const SizedBox(width: 12),
                                      const Text('添加朋友'),
                                    ],
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'group',
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.groups_outlined,
                                      ),
                                      const SizedBox(width: 12),
                                      const Text('创建群聊'),
                                    ],
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'refresh',
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.refresh,
                                      ),
                                      const SizedBox(width: 12),
                                      const Text('刷新消息'),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          if (_mobileConversationOpen.value)
                            Obx(() {
                              final id = chat.selectedFriend.value;
                              if (id == groupPeerId) {
                                return IconButton(
                                  tooltip: '群成员',
                                  onPressed: _showPublicGroupMembers,
                                  icon: const Icon(Icons.people_outline_rounded),
                                );
                              }
                              if (chat.privateGroups.value.any(
                                (group) => group['group_id'] == id,
                              )) {
                                return IconButton(
                                  tooltip: '群成员与管理',
                                  onPressed: () => _showGroupMembersDialog(id),
                                  icon: const Icon(Icons.people_outline_rounded),
                                );
                              }
                              final online = chat.friends.value.any(
                                (f) => f['user_id'] == id && f['online'] == true,
                              );
                              if (!online) return const SizedBox.shrink();
                              return Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: '语音通话',
                                    onPressed: () => chat.startCall(id),
                                    icon: const Icon(Icons.call_rounded),
                                  ),
                                  IconButton(
                                    tooltip: '视频通话',
                                    onPressed: () =>
                                        chat.startCall(id, video: true),
                                    icon: const Icon(Icons.videocam_rounded),
                                  ),
                                ],
                              );
                            }),
                        ],
                      ),
                    ),
                  ),
            bottomNavigationBar: Rx(() {
              if (_isWide ||
                  !chat.loggedIn.value ||
                  _mobileConversationOpen.value ||
                  chat.callState.value != 'idle') {
                return const SizedBox.shrink();
              }
              return Container(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  border: Border(
                    top: BorderSide(
                      color: Theme.of(context).dividerColor,
                      width: 0.6,
                    ),
                  ),
                ),
                child: BottomNavigationBar(
                  currentIndex: _mobileTab.value,
                  onTap: (index) {
                    _mobileTab.value = index;
                    _mobileConversationOpen.value = false;
                    _mobileSearchController.clear();
                    _mobileSearchQuery.value = '';
                  },
                  type: BottomNavigationBarType.fixed,
                  backgroundColor: Theme.of(context).colorScheme.surface,
                  elevation: 0,
                  selectedItemColor: Theme.of(context).colorScheme.primary,
                  unselectedItemColor: Theme.of(context)
                      .colorScheme
                      .onSurfaceVariant,
                  selectedFontSize: 11,
                  unselectedFontSize: 11,
                  iconSize: 22,
                  items: [
                    BottomNavigationBarItem(
                      icon: Obx(
                        () => _navUnreadDot(
                          const Icon(Icons.chat_bubble_outline),
                          chat.unread.value.values.any((count) => count > 0),
                        ),
                      ),
                      activeIcon: Obx(
                        () => _navUnreadDot(
                          const Icon(Icons.chat_bubble),
                          chat.unread.value.values.any((count) => count > 0),
                        ),
                      ),
                      label: '消息',
                    ),
                    BottomNavigationBarItem(
                      icon: Obx(
                        () => _friendRequestNavIcon(
                          Icons.people_alt_outlined,
                          chat.pendingRequests.length,
                        ),
                      ),
                      activeIcon: Obx(
                        () => _friendRequestNavIcon(
                          Icons.people_alt,
                          chat.pendingRequests.length,
                        ),
                      ),
                      label: '通讯录',
                    ),
                    const BottomNavigationBarItem(
                      icon: Icon(Icons.explore_outlined),
                      activeIcon: Icon(Icons.explore),
                      label: '发现',
                    ),
                    const BottomNavigationBarItem(
                      icon: Icon(Icons.person_outline),
                      activeIcon: Icon(Icons.person),
                      label: '我',
                    ),
                  ],
                ),
              );
            }),
            body: Rx(() {
              if (_isWide) return chatView();
              if (_mobileConversationOpen.value) return chatView();
              switch (_mobileTab.value) {
                case 0:
                  return _mobileMessagesPage();
                case 1:
                  return _mobileContactsPage();
                case 2:
                  {
                    return _mobileDiscoverPage();
                  }
                default:
                  return _mobileMePage();
              }
            }),
          ),
          _globalCallOverlay(),
        ]),
      );
    });
  }

  Widget _globalCallOverlay() => Obx(() {
    final state = chat.callState.value;
    _syncCallScreenAwake(state != 'idle');
    _syncCallBackgroundService(state, chat.callMedia.value == 'video');
    if (state == 'idle') {
      if (_isCallMiniaturized.value) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _isCallMiniaturized.value) {
            _isCallMiniaturized.value = false;
          }
        });
      }
      _stopIOSCallPictureInPicture();
      return const SizedBox.shrink();
    }

    final service = chat.activeCallService;
    final isIncoming = state == 'incoming';
    final isVideo = chat.callMedia.value == 'video';
    final isWideCall = MediaQuery.sizeOf(context).width >= 700;
    final peer = chat.callPeerId.value;
    _prepareIOSCallPictureInPicture();

    if (_isCallMiniaturized.value) {
      final miniWidth = isWideCall ? 236.0 : 148.0;
      final miniHeight = isWideCall ? 176.0 : 190.0;
      return Positioned(
        right: 12,
        top: isWideCall ? 16 : 76,
        width: miniWidth,
        height: miniHeight,
        child: Material(
          color: const Color(0xFF202830),
          elevation: 12,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (isVideo && service != null)
                ValueListenableBuilder(
                  valueListenable: service.remoteRenderer,
                  builder: (context, rendererValue, _) => RTCVideoView(
                    service.remoteRenderer,
                    key: ValueKey(
                      'mini-${identityHashCode(service)}-${rendererValue.renderVideo}',
                    ),
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  ),
                )
              else
                const Center(
                  child: Icon(
                    Icons.account_circle_rounded,
                    color: Colors.white70,
                    size: 58,
                  ),
                ),
              Positioned(
                left: 8,
                right: 8,
                top: 8,
                child: Text(
                  peer,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                  ),
                ),
              ),
              Positioned(
                right: 6,
                bottom: 6,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _miniCallControl(
                      Icons.open_in_full_rounded,
                      '恢复通话',
                      () => _isCallMiniaturized.value = false,
                    ),
                    const SizedBox(width: 4),
                    _miniCallControl(
                      Icons.call_end_rounded,
                      '挂断',
                      chat.hangupCall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_isInPictureInPicture.value) {
      return Positioned.fill(
        child: Material(
          color: const Color(0xFF101419),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (isVideo && service != null)
                ValueListenableBuilder(
                  valueListenable: service.remoteRenderer,
                  builder: (context, rendererValue, _) {
                    return RTCVideoView(
                      service.remoteRenderer,
                      key: ValueKey(
                        'pip-remote-${identityHashCode(service)}-${rendererValue.renderVideo}',
                      ),
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    );
                  },
                )
              else
                Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFF26313B), Color(0xFF101419)],
                    ),
                  ),
                  child: Center(
                    child: CircleAvatar(
                      radius: 34,
                      backgroundColor: const Color(0xFF34433F),
                      child: Text(
                        peer.isEmpty ? '?' : peer.substring(0, 1).toUpperCase(),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 28,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 8,
                right: 8,
                bottom: 6,
                child: Text(
                  peer,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Positioned.fill(
      child: Material(
        color: const Color(0xFF101419),
        child: SafeArea(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (isVideo && service != null)
                Positioned.fill(
                  child: ValueListenableBuilder(
                    valueListenable: service.remoteRenderer,
                    builder: (context, rendererValue, _) {
                      // flutter_webrtc's native RTCVideoView chooses its
                      // Texture child during build. Rebuild that child when
                      // srcObject changes renderVideo from false to true.
                      return RTCVideoView(
                        service.remoteRenderer,
                        key: ValueKey(
                          'remote-${identityHashCode(service)}-${rendererValue.renderVideo}',
                        ),
                        objectFit:
                            RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                      );
                    },
                  ),
                )
              else
                Positioned.fill(
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xFF26313B), Color(0xFF101419)],
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        CircleAvatar(
                          radius: isWideCall ? 62 : 52,
                          backgroundColor: const Color(0xFF34433F),
                          child: Text(
                            peer.isEmpty
                                ? '?'
                                : peer.substring(0, 1).toUpperCase(),
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: isWideCall ? 44 : 36,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          peer,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          isIncoming ? '邀请你进行通话' : chat.callStatus.value,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: 116,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black.withValues(alpha: 0.62),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: isWideCall ? 28 : 18,
                right: isWideCall ? 28 : 18,
                top: 12,
                child: Row(
                  children: [
                    if (!isIncoming)
                      IconButton(
                        tooltip: '缩小通话窗口',
                        onPressed: _minimizeCallToChat,
                        icon: const Icon(
                          Icons.picture_in_picture_alt_rounded,
                          color: Colors.white,
                          size: 23,
                        ),
                      ),
                    const Icon(Icons.circle, color: Color(0xFF20D477), size: 9),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            peer,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            isIncoming ? '来电' : chat.callStatus.value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (isVideo && service != null && !isIncoming)
                Positioned(
                  top: isWideCall ? 82 : 76,
                  right: isWideCall ? 28 : 16,
                  width: isWideCall ? 220 : 116,
                  height: isWideCall ? 164 : 154,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xFF252B32),
                        border: Border.all(color: Colors.white24, width: 1),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ValueListenableBuilder(
                            valueListenable: service.localRenderer,
                            builder: (context, rendererValue, _) {
                              return RTCVideoView(
                                service.localRenderer,
                                key: ValueKey(
                                  'local-${identityHashCode(service)}-${rendererValue.renderVideo}',
                                ),
                                mirror: true,
                                objectFit: RTCVideoViewObjectFit
                                    .RTCVideoViewObjectFitCover,
                              );
                            },
                          ),
                          Positioned(
                            left: 8,
                            bottom: 7,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black54,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Text(
                                '我',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: EdgeInsets.fromLTRB(
                    isWideCall ? 24 : 12,
                    38,
                    isWideCall ? 24 : 12,
                    isWideCall ? 26 : 18,
                  ),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.82),
                      ],
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isIncoming) ...[
                        Text(
                          '$peer 邀请你进行${isVideo ? '视频' : '语音'}通话',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 20),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _callActionButton(
                              icon: Icons.call_end_rounded,
                              label: '拒绝',
                              color: const Color(0xFFE5484D),
                              onPressed: chat.rejectIncomingCall,
                              wide: isWideCall,
                            ),
                            const SizedBox(width: 28),
                            _callActionButton(
                              icon: Icons.call_rounded,
                              label: '接听',
                              color: const Color(0xFF16A765),
                              onPressed: chat.acceptIncomingCall,
                              wide: isWideCall,
                            ),
                          ],
                        ),
                      ] else ...[
                        Text(
                          chat.callStatus.value,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 18),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: isWideCall ? 28 : 18,
                          runSpacing: 14,
                          children: [
                            if (isVideo)
                              _callActionButton(
                                icon: chat.callCameraEnabled.value
                                    ? Icons.videocam_rounded
                                    : Icons.videocam_off_rounded,
                                label: chat.callCameraEnabled.value
                                    ? '摄像头'
                                    : '打开摄像头',
                                color: chat.callCameraEnabled.value
                                    ? const Color(0xFF343B43)
                                    : const Color(0xFF59616B),
                                onPressed: chat.toggleCallCamera,
                                wide: isWideCall,
                              ),
                            _callActionButton(
                              icon: chat.callMicrophoneEnabled.value
                                  ? Icons.mic_rounded
                                  : Icons.mic_off_rounded,
                              label: chat.callMicrophoneEnabled.value
                                  ? '麦克风'
                                  : '已静音',
                              color: chat.callMicrophoneEnabled.value
                                  ? const Color(0xFF343B43)
                                  : const Color(0xFF59616B),
                              onPressed: chat.toggleCallMicrophone,
                              wide: isWideCall,
                            ),
                            if (isVideo)
                              _callActionButton(
                                icon: Icons.cameraswitch_rounded,
                                label: '切换摄像头',
                                color: const Color(0xFF343B43),
                                onPressed: chat.switchCallCamera,
                                wide: isWideCall,
                              ),
                            _callActionButton(
                              icon: Icons.call_end_rounded,
                              label: '挂断',
                              color: const Color(0xFFE5484D),
                              onPressed: chat.hangupCall,
                              wide: isWideCall,
                              prominent: true,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  });

  String _mobileChatTitle() {
    final id = chat.selectedFriend.value;
    if (id == groupPeerId) return '公共群聊';
    for (final group in chat.privateGroups.value) {
      if (group['group_id'] == id) return (group['name'] ?? id).toString();
    }
    for (final group in chat.exitedGroups.value) {
      if (group['group_id'] == id) return (group['name'] ?? id).toString();
    }
    for (final friend in chat.friends.value) {
      if (friend['user_id'] == id) return (friend['nickname'] ?? id).toString();
    }
    return id.isEmpty ? '聊天' : id;
  }

  Widget _mobileMessagesPage() => Container(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: Column(
      children: [
        _mobileSearchBar('搜索'),
        Expanded(
          child: Obx(() {
            final lastMessages = chat.conversationLastMessages.value;
            final unread = chat.unread.value;
            final query = _mobileSearchQuery.value.trim().toLowerCase();
            final entries = <Map<String, dynamic>>[
              {
                'id': groupPeerId,
                'title': '公共群聊',
                'group': true,
                'subtitle': 'GroupIM 公共群',
              },
              ...chat.privateGroups.map(
                (group) => {
                  'id': group['group_id'].toString(),
                  'title': (group['name'] ?? group['group_id']).toString(),
                  'group': true,
                  'subtitle':
                      '群聊 · ${group['owner_id'] == chat.username.value ? '群主' : '群成员'}',
                },
              ),
              ...chat.exitedGroups.map(
                (group) => {
                  'id': group['group_id'].toString(),
                  'title': (group['name'] ?? group['group_id']).toString(),
                  'group': true,
                  'subtitle': '已退出群聊 · 历史记录',
                  'exited': true,
                },
              ),
              ...chat.conversationFriends.map(
                (friend) => {
                  'id': friend['user_id'].toString(),
                  'title': (friend['nickname'] ?? friend['user_id']).toString(),
                  'group': false,
                  'subtitle': friend['online'] == true ? '在线' : '离线',
                },
              ),
            ];
            entries.sort((a, b) {
              final aTime = lastMessages[a['id']]?.timestamp ?? 0;
              final bTime = lastMessages[b['id']]?.timestamp ?? 0;
              return bTime.compareTo(aTime);
            });
            final filtered = entries.where((entry) {
              if (chat.isConversationHidden(entry['id'].toString())) {
                return false;
              }
              if (query.isEmpty) return true;
              final id = entry['id'].toString().toLowerCase();
              final title = entry['title'].toString().toLowerCase();
              final preview = _mobileMessagePreview(lastMessages[entry['id']])
                  .toLowerCase();
              return id.contains(query) ||
                  title.contains(query) ||
                  preview.contains(query);
            }).toList();

            if (filtered.isEmpty) {
              return const Center(
                child: Text(
                  '没有找到相关会话',
                  style: TextStyle(color: Color(0xFF999999)),
                ),
              );
            }
            return ListView.separated(
              itemCount: filtered.length,
              separatorBuilder: (_, _) => Divider(
                height: 1,
                thickness: 0.5,
                indent: 84,
                color: Theme.of(context).dividerColor,
              ),
              itemBuilder: (context, index) {
                final entry = filtered[index];
                final id = entry['id'].toString();
                final title = entry['title'].toString();
                final message = lastMessages[id];
                final count = unread[id] ?? 0;
                return _MobileSwipeDelete(
                  key: ValueKey('mobile-conversation-$id'),
                  enabled: id != groupPeerId,
                  onDelete: () => unawaited(chat.deleteConversation(id)),
                  child: InkWell(
                  onTap: () => _selectAndClose(() {
                    if (id == groupPeerId) {
                      chat.selectGroup();
                    } else {
                      chat.selectFriend(id);
                    }
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 11,
                    ),
                    child: Row(
                      children: [
                        _mobileAvatar(
                          title,
                          group: entry['group'] == true,
                          radius: 26,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 16,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurface,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    _mobileConversationTime(message?.timestamp),
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: Color(0xFF999999),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      _mobileMessagePreview(message),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: Color(0xFF999999),
                                      ),
                                    ),
                                  ),
                                  if (count > 0) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      constraints: const BoxConstraints(
                                        minWidth: 18,
                                        minHeight: 18,
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                      ),
                                      alignment: Alignment.center,
                                      decoration: const BoxDecoration(
                                        color: Color(0xFFFA5151),
                                        shape: BoxShape.circle,
                                      ),
                                      child: Text(
                                        count > 99 ? '99+' : '$count',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
                                          height: 1.2,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                        if (entry['group'] == true && id != groupPeerId)
                          PopupMenuButton<String>(
                            tooltip: '群聊操作',
                            icon: const Icon(Icons.more_vert_rounded),
                            onSelected: (action) async {
                              if (action == 'members') {
                                _showGroupMembersDialog(id);
                              } else if (action == 'invite') {
                                _showInviteToGroupDialog(id);
                              } else if (action == 'leave') {
                                final confirmed = await LayerX.confirm(
                                  '退出后，你将不再接收这个群的新消息。是否退出“$title”？',
                                  context: context,
                                  title: '退出群聊？',
                                  yesText: '退出',
                                  noText: '取消',
                                  barrierDismissible: true,
                                );
                                if (confirmed == true) {
                                  chat.leavePrivateGroup(id);
                                }
                              } else if (action == 'hide') {
                                final exited = entry['exited'] == true;
                                final confirmed = await LayerX.confirm(
                                  exited
                                      ? '仅从你的消息列表中移除已退出群聊“$title”，不影响其他成员。'
                                      : '仅从你的消息列表中删除“$title”，不会退出群聊，也不会影响群内其他成员。',
                                  context: context,
                                  title: '删除群聊？',
                                  yesText: '删除',
                                  noText: '取消',
                                  barrierDismissible: true,
                                );
                                if (confirmed == true) {
                                  await chat.hideConversationLocally(id);
                                }
                              }
                            },
                            itemBuilder: (_) => [
                              if (entry['exited'] != true) ...[
                                const PopupMenuItem(
                                  value: 'members',
                                  child: Text('群成员与管理'),
                                ),
                                const PopupMenuItem(
                                  value: 'invite',
                                  child: Text('邀请成员'),
                                ),
                                const PopupMenuItem(
                                  value: 'leave',
                                  child: Text('退出群聊'),
                                ),
                              ],
                              const PopupMenuItem(
                                value: 'hide',
                                child: Text('从消息列表删除'),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  ),
                );
              },
            );
          }),
        ),
      ],
    ),
  );

  Widget _mobileContactsPage() => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: Column(
      children: [
        _mobileSearchBar('搜索联系人'),
        Expanded(
          child: Obx(() {
            final query = _mobileSearchQuery.value.trim().toLowerCase();
            final friends = chat.friends.where((friend) {
              final name = (friend['nickname'] ?? friend['user_id'])
                  .toString()
                  .toLowerCase();
              final id = friend['user_id'].toString().toLowerCase();
              return query.isEmpty ||
                  name.contains(query) ||
                  id.contains(query);
            }).toList();
            return ListView(
              children: [
                ListTile(
                  leading: _mobileAvatar(
                    '新的朋友',
                    color: const Color(0xFFFA9D3B),
                  ),
                  title: const Text('新的朋友'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (chat.pendingRequests.isNotEmpty)
                        _mobileUnreadBadge(chat.pendingRequests.length),
                      const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
                    ],
                  ),
                  onTap: () => _showFriendRequestsSheet(),
                ),
                const Divider(height: 1, indent: 72),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 18, 16, 8),
                  child: Text(
                    '我的好友',
                    style: TextStyle(fontSize: 12, color: Color(0xFF888888)),
                  ),
                ),
                if (friends.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      '暂无匹配的好友',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF999999)),
                    ),
                  ),
                ...friends.map((friend) {
                  final id = friend['user_id'].toString();
                  final name = (friend['nickname'] ?? id).toString();
                  return Column(
                    children: [
                      ListTile(
                        leading: _mobileAvatar(
                          name,
                          avatarUrl: friend['avatar_url']?.toString(),
                        ),
                        title: Text(name),
                        subtitle: Text(
                          id,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF999999),
                          ),
                        ),
                        trailing: Icon(
                          Icons.circle,
                          size: 8,
                          color: friend['online'] == true
                              ? const Color(0xFF07C160)
                              : const Color(0xFFCCCCCC),
                        ),
                        onTap: () => _showMobileContactProfile(id),
                      ),
                      const Divider(height: 1, indent: 72),
                    ],
                  );
                }),
              ],
            );
          }),
        ),
      ],
    ),
  );

  /// On mobile, contacts open a profile first; only its actions start a chat/call.
  void _showMobileContactProfile(String id) {
    unawaited(
      rxr.to<void>(
        AppRoutePaths.mobileContactProfile,
        arguments: MobileContactProfileArgs(
          chat: chat,
          friendId: id,
          onMessage: () {
            _mobileTab.value = 0;
            _selectAndClose(() => chat.selectFriend(id));
          },
        ),
      ),
    );
  }

  void _showFriendRequestsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.65,
          child: Obx(() {
            if (chat.pendingRequests.isEmpty) {
              return const Center(child: Text('暂无新的好友申请'));
            }
            return ListView(
              children: [
                const Padding(
                  padding: EdgeInsets.all(18),
                  child: Text(
                    '新的朋友',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
                ...chat.pendingRequests.map((request) {
                  final id = request['user_id'].toString();
                  final name = (request['nickname'] ?? id).toString();
                  return ListTile(
                    leading: _mobileAvatar(name),
                    title: Text(name),
                    subtitle: Text(id),
                    trailing: Wrap(
                      spacing: 4,
                      children: [
                        IconButton(
                          tooltip: '接受',
                          onPressed: () => chat.acceptFriendRequest(id),
                          icon: const Icon(
                            Icons.check_circle,
                            color: Color(0xFF07C160),
                          ),
                        ),
                        IconButton(
                          tooltip: '拒绝',
                          onPressed: () => chat.rejectFriendRequest(id),
                          icon: const Icon(
                            Icons.close,
                            color: Color(0xFF999999),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            );
          }),
        ),
      ),
    );
  }

  Widget _mobileDiscoverPage() => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: ListView(
      children: [
        const SizedBox(height: 10),
        ListTile(
          tileColor: Theme.of(context).colorScheme.surface,
          leading: _mobileAvatar('公共群聊', group: true),
          title: const Text('公共群聊'),
          subtitle: const Text('进入所有在线成员可见的群聊'),
          trailing: const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
          onTap: () => _selectAndClose(chat.selectGroup),
        ),
        const SizedBox(height: 10),
        ListTile(
          tileColor: Theme.of(context).colorScheme.surface,
          leading: _mobileAvatar('我的群聊', group: true),
          title: const Text('我的群聊'),
          subtitle: Text('${chat.privateGroups.length} 个群组'),
          trailing: const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
          onTap: _showMobileGroupsSheet,
        ),
        const SizedBox(height: 10),
        ListTile(
          tileColor: Theme.of(context).colorScheme.surface,
          leading: _mobileAvatar('添加朋友', color: const Color(0xFFFA9D3B)),
          title: const Text('添加朋友'),
          trailing: const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
          onTap: _showAddFriendDialog,
        ),
      ],
    ),
  );

  void _showMobileGroupsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.7,
          child: Obx(
            () => ListView(
              children: [
                const Padding(
                  padding: EdgeInsets.all(18),
                  child: Text(
                    '我的群聊',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
                ListTile(
                  leading: _mobileAvatar('公共群聊', group: true),
                  title: const Text('公共群聊'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _selectAndClose(chat.selectGroup);
                  },
                ),
                ...chat.privateGroups.map((group) {
                  final id = group['group_id'].toString();
                  final name = (group['name'] ?? id).toString();
                  return ListTile(
                    leading: _mobileAvatar(name, group: true),
                    title: Text(name),
                    subtitle: Text(id),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _selectAndClose(() => chat.selectFriend(id));
                    },
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _mobileMePage() => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: ListView(
      children: [
        Material(
          color: Theme.of(context).colorScheme.surface,
          child: InkWell(
            onTap: () {
              chat.requestProfile();
              unawaited(
                rxr.to<void>(AppRoutePaths.mobileProfile, arguments: chat),
              );
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 26),
              child: Obx(() {
                final nickname = chat.nickname.value.trim().isEmpty
                    ? chat.username.value
                    : chat.nickname.value;
                return Row(
                  children: [
                    _mobileAvatar(
                      nickname,
                      radius: 32,
                      avatarUrl: chat.profile.value['avatar_url']?.toString(),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            nickname,
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 7),
                          Text(
                            '账号：${chat.username.value}',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.qr_code_2,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      size: 24,
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.chevron_right,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ],
                );
              }),
            ),
          ),
        ),
        const SizedBox(height: 10),
        ListTile(
          tileColor: Theme.of(context).colorScheme.surface,
          leading: const Icon(Icons.settings_rounded, color: Color(0xFF07C160)),
          title: const Text('设置'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _showSettingsDialog,
        ),
        const SizedBox(height: 10),
      ],
    ),
  );

  Widget _mobileSearchBar(String hint) => Rx(
    () => Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: SizedBox(
        height: 36,
        child: TextField(
          controller: _mobileSearchController,
          onChanged: (value) => _mobileSearchQuery.value = value,
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: const TextStyle(color: Color(0xFF999999), fontSize: 14),
            prefixIcon: const Icon(
              Icons.search,
              size: 19,
              color: Color(0xFF999999),
            ),
            suffixIcon: _mobileSearchQuery.value.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close, size: 17),
                    onPressed: () {
                      _mobileSearchController.clear();
                      _mobileSearchQuery.value = '';
                    },
                  ),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            filled: true,
            fillColor: Theme.of(context).brightness == Brightness.dark
                ? const Color(0xFF303030)
                : const Color(0xFFF2F2F2),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(7),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(7),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(7),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
    ),
  );

  Widget _mobileAvatar(
    String label, {
    bool group = false,
    double radius = 23,
    Color? color,
    String? avatarUrl,
  }) {
    final background =
        color ?? (group ? const Color(0xFFDCEFE4) : const Color(0xFFE8E8E8));
    final initial = label.isEmpty
        ? '?'
        : String.fromCharCode(label.runes.first);
    final imageUrl = avatarUrl?.trim() ?? '';
    return CircleAvatar(
      radius: radius,
      backgroundColor: background,
      backgroundImage: imageUrl.isEmpty
          ? null
          : NetworkImage(
              Uri.parse(httpBase).resolve(imageUrl).toString(),
              headers: {'Authorization': 'Bearer ${chat.token.value}'},
            ),
      child: group
          ? Icon(
              Icons.groups_rounded,
              color: const Color(0xFF16864A),
              size: radius * 1.05,
            )
          : imageUrl.isNotEmpty
          ? null
          : Text(
              initial,
              style: TextStyle(
                color: const Color(0xFF333333),
                fontSize: radius * 0.78,
                fontWeight: FontWeight.w500,
              ),
            ),
    );
  }

  String _mobileDisplayName(String userId) {
    for (final friend in chat.friends.value) {
      if (friend['user_id'] == userId) {
        return (friend['nickname'] ?? userId).toString();
      }
    }
    for (final user in chat.onlineUsers.value) {
      if (user['user_id'] == userId) {
        return (user['nickname'] ?? userId).toString();
      }
    }
    return userId;
  }

  Widget _mobileChatAvatar(String name) {
    final label = name.isEmpty ? '?' : String.fromCharCode(name.runes.first);
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFFDCEFE4),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Color(0xFF16864A),
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _friendRequestNavIcon(IconData icon, int count) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(icon),
        if (count > 0)
          Positioned(
            right: -9,
            top: -7,
            child: Container(
              constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFFFA5151),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white, width: 1.5),
              ),
              child: Text(
                count > 99 ? '99+' : '$count',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _mobileUnreadBadge(int count) => Container(
    constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
    padding: const EdgeInsets.symmetric(horizontal: 5),
    decoration: BoxDecoration(
      color: const Color(0xFFFA5151),
      borderRadius: BorderRadius.circular(9),
    ),
    child: Center(
      widthFactor: 1,
      heightFactor: 1,
      child: Text(
        count > 99 ? '99+' : '$count',
        style: const TextStyle(color: Colors.white, fontSize: 10),
      ),
    ),
  );

  String _mobileMessagePreview(ChatMessage? message) {
    if (message == null) return '点击开始聊天';
    final prefix = message.isMine(chat.username.value) ? '我：' : '';
    switch (message.kind) {
      case MsgKind.image:
        return '$prefix[图片]';
      case MsgKind.video:
        return '$prefix[视频]';
      case MsgKind.voice:
        return '$prefix[语音]';
      case MsgKind.file:
        return '$prefix[文件]';
      case MsgKind.text:
        return '$prefix${message.message.replaceAll('\n', ' ')}';
    }
  }

  String _mobileConversationTime(int? timestamp) {
    if (timestamp == null || timestamp <= 0) return '';
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final now = DateTime.now();
    if (date.year == now.year &&
        date.month == now.month &&
        date.day == now.day) {
      final hour = date.hour.toString().padLeft(2, '0');
      final minute = date.minute.toString().padLeft(2, '0');
      return '$hour:$minute';
    }
    if (date.year == now.year) return '${date.month}/${date.day}';
    return '${date.year}/${date.month}/${date.day}';
  }

  Widget _desktopNavRail() {
    return Obx(
      () => Container(
        width: 56,
        color: DesktopWindowTheme.backgroundColor.value,
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              const SizedBox(height: 18),
              Tooltip(
                message: '个人资料',
                child: InkWell(
                  borderRadius: BorderRadius.circular(13),
                  onTap: _showProfileDialog,
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: const Color(0xFF07C160),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: const Icon(
                      Icons.forum_rounded,
                      color: Colors.white,
                      size: 25,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 34),
              _railButton(
                Icons.chat_bubble_rounded,
                '消息',
                _desktopTab.value == 0,
                () {
                  _desktopTab.value = 0;
                },
              ),
              _railButton(
                Icons.people_alt_rounded,
                '通讯录',
                _desktopTab.value == 1,
                () {
                  _desktopTab.value = 1;
                },
              ),
              _railButton(
                Icons.person_add_alt_1_rounded,
                '添加好友',
                false,
                _showAddFriendDialog,
              ),
              const Spacer(),
              _railButton(
                Icons.settings_rounded,
                '设置',
                false,
                _showSettingsDialog,
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _railButton(
    IconData icon,
    String tooltip,
    bool selected,
    VoidCallback onPressed,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 13),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          fixedSize: const Size(48, 48),
          backgroundColor: selected
              ? const Color(0xFFD9F2E4)
              : Colors.transparent,
          foregroundColor: selected
              ? const Color(0xFF07A94E)
              : const Color(0xFF555555),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        icon: Obx(
          () => Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(icon, size: 23),
              if (tooltip == '消息' &&
                  chat.unread.value.values.any((count) => count > 0))
                Positioned(
                  right: -7,
                  top: -6,
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFA5151),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFFE7E7E7),
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
              if (tooltip == '通讯录' && chat.pendingRequests.isNotEmpty)
              Positioned(
                right: -8,
                top: -7,
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 17,
                    minHeight: 17,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFA5151),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: const Color(0xFFE7E7E7),
                      width: 1.5,
                    ),
                  ),
                  child: Text(
                    chat.pendingRequests.length > 99
                        ? '99+'
                        : '${chat.pendingRequests.length}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _navUnreadDot(Widget child, bool show) => Stack(
    clipBehavior: Clip.none,
    children: [
      child,
      if (show)
        Positioned(
          right: -5,
          top: -3,
          child: Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              color: const Color(0xFFFA5151),
              shape: BoxShape.circle,
              border: Border.all(
                color: Theme.of(context).colorScheme.surface,
                width: 1.5,
              ),
            ),
          ),
        ),
    ],
  );

  Widget _desktopChatHeader() {
    return Obx(() {
      final id = chat.selectedFriend.value;
      var isGroup = id == groupPeerId;
      var title = id.isEmpty ? '选择一个会话' : id;
      if (id == groupPeerId) {
        title = chat.publicGroupName.value;
      } else {
        for (var i = 0; i < chat.privateGroups.length; i++) {
          final group = chat.privateGroups[i];
          if (group['group_id'] == id) {
            title = (group['name'] ?? id).toString();
            isGroup = true;
            break;
          }
        }
        if (title == id) {
          for (var i = 0; i < chat.onlineUsers.length; i++) {
            final user = chat.onlineUsers[i];
            if (user['user_id'] == id) {
              title = (user['nickname'] ?? id).toString();
              break;
            }
          }
        }
      }

      var isFriend = false;
      for (var i = 0; i < chat.friends.length; i++) {
        if (chat.friends[i]['user_id'] == id) {
          isFriend = true;
          break;
        }
      }

      final theme = Theme.of(context);
      // 标题栏底色跟「颜色标题栏」一致，文字/图标按底色亮度自动取对比色，
      // 换成深色主题时也不会出现「深底深字」看不见。
      final barColor = DesktopWindowTheme.isWindowsDesktop
          ? Color.alphaBlend(DesktopWindowTheme.backgroundColor.value, Colors.white)
          : theme.colorScheme.surface;
      final barDark = barColor.computeLuminance() < 0.45;
      final titleColor = barDark
          ? const Color(0xFFF2F2F2)
          : const Color(0xFF202124);
      final subColor = barDark
          ? const Color(0xFFAEB7BF)
          : const Color(0xFF6B7480);
      final actionColor = barDark
          ? const Color(0xFFCFD7DD)
          : const Color(0xFF5F6A73);

      return Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        decoration: BoxDecoration(
          color: barColor,
          // border: Border(bottom: BorderSide(color: theme.dividerColor)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: titleColor,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        Icons.circle,
                        size: 7,
                        color: chat.connected.value
                            ? const Color(0xFF07C160)
                            : Colors.orange,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        chat.connected.value
                            ? (isGroup ? '群聊 · 已连接' : '已连接')
                            : '正在连接…',
                        style: TextStyle(color: subColor, fontSize: 12),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (isGroup)
              IconButton(
                tooltip: id == groupPeerId ? '群聊资料' : '群成员与管理',
                onPressed: () {
                  if (id == groupPeerId) {
                    _desktopGroupInfoOpen.value = !_desktopGroupInfoOpen.value;
                    if (_desktopGroupInfoOpen.value) {
                      chat.requestPublicGroupMembers();
                    }
                  } else {
                    _showGroupMembersDialog(id);
                  }
                },
                icon: Icon(Icons.more_horiz_rounded, color: actionColor),
              ),
            if (!isGroup && isFriend) ...[
              IconButton(
                tooltip: '语音通话',
                onPressed: () => chat.startCall(id),
                icon: const Icon(Icons.call_rounded, color: Color(0xFF07C160)),
              ),
              IconButton(
                tooltip: '视频通话',
                onPressed: () => chat.startCall(id, video: true),
                icon: const Icon(
                  Icons.videocam_rounded,
                  color: Color(0xFF07C160),
                ),
              ),
            ],
            
          ],
        ),
      );
    });
  }

  Widget chatView() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final isWide = _isWide;

    return Stack(
      children: [
        if (isWide)
          Row(
            children: [
              _desktopNavRail(),
              Obx(
                () => Container(
                  width: 300,
                  color: DesktopWindowTheme.backgroundColor.value,
                  child: ClipRRect(
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(14),
                      bottomLeft: Radius.circular(14),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Container(
                      decoration: BoxDecoration(
                        color: DesktopWindowTheme.isWindowsDesktop
                            ? DesktopWindowTheme.conversationPanelColor
                            : Theme.of(context).colorScheme.surface,
                        // border: Border(
                        //   right: BorderSide(
                        //     color: Theme.of(context).dividerColor,
                        //   ),
                        // ),
                      ),
                      child: _desktopTab.value == 0
                          ? friendPanel()
                          : Material(
                              color: Colors.transparent,
                              child: _desktopContactsPanel(),
                            ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Obx(
                  () => Container(
                    color: DesktopWindowTheme.isWindowsDesktop
                        ? DesktopWindowTheme.conversationContentColor
                        : Theme.of(context).scaffoldBackgroundColor,
                    child: _desktopTab.value == 0
                        ? Column(
                            children: [
                              _desktopChatHeader(),
                              Expanded(child: messageList()),
                              messageInput(),
                            ],
                          )
                        : _desktopContactProfile(),
                  ),
                ),
              ),
              Obx(
                () =>
                    _desktopGroupInfoOpen.value &&
                        _desktopTab.value == 0 &&
                        chat.selectedFriend.value == groupPeerId
                    ? _desktopPublicGroupInfoPanel()
                    : const SizedBox.shrink(),
              ),
            ],
          )
        else
          Column(
            children: [
              Expanded(
                child: Container(
                  color: dark
                      ? const Color(0xFF000000)
                      : const Color(0xFFEDEDED),
                  child: messageList(),
                ),
              ),
              messageInput(),
            ],
          ),

        // ========== 微信风格录音浮层 ==========
        Obx(() {
          if (!chat.recording.value) return const SizedBox.shrink();

          final cancel = chat.cancelling.value;
          final sec = chat.recordSeconds.value;

          return Positioned.fill(
            child: IgnorePointer(
              // 不拦截下面的手势
              child: Container(
                color: Colors.black.withValues(alpha: 0.45),
                alignment: Alignment.center,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: 160,
                  height: 160,
                  decoration: BoxDecoration(
                    color: cancel
                        ? const Color(0xFFE64340)
                        : const Color(0xFF4C4C4C),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        cancel ? Icons.undo_rounded : Icons.mic,
                        size: 48,
                        color: Colors.white,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        cancel ? '松开取消' : '$sec″',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (!cancel) ...[
                        const SizedBox(height: 6),
                        const Text(
                          '上滑取消',
                          style: TextStyle(color: Colors.white70, fontSize: 12),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget chatView111() {
    final isWide = _isWide;

    return Column(
      children: [
        // 顶部状态条
        Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(
            horizontal: 14,
            vertical: isWide ? 9 : 7,
          ),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Row(
            children: [
              Icon(
                Icons.circle,
                size: 10,
                color: chat.connected.value ? Colors.green : Colors.orange,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${chat.nickname.value}  ·  ${chat.status.value}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: isWide
              ? Row(
                  children: [
                    // 中间：聊天区域
                    Expanded(
                      child: Column(
                        children: [
                          Expanded(child: messageList()),
                          messageInput(),
                        ],
                      ),
                    ),
                    // 右侧：在线用户
                    Container(
                      width: 240,
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerLow,
                        border: Border(
                          left: BorderSide(
                            color: Theme.of(context).dividerColor,
                          ),
                        ),
                      ),
                      child: friendPanel(),
                    ),
                  ],
                )
              // 窄屏：只有聊天区，列表走 Drawer
              : Column(
                  children: [
                    Expanded(child: messageList()),
                    messageInput(),
                  ],
                ),
        ),
      ],
    );
  }

  Widget messageList() {
    return Obx(() {
      final mode = AppThemeController.mode;
      final dark =
          mode == ThemeMode.dark ||
          (mode == ThemeMode.system &&
              Theme.of(context).brightness == Brightness.dark);
      final friendId = chat.selectedFriend.value;
      final visibleMessages = chat.messages
          .where((item) => item.peerId == friendId)
          .toList();

      if (friendId.isEmpty) {
        return const Center(child: Text('请从右侧选择公共群聊或用户'));
      }

      if (visibleMessages.isEmpty) {
        final hint = friendId == groupPeerId
            ? '公共群聊还没有消息，发送一条让所有在线用户看到吧'
            : '还没有聊天记录，发送一条消息吧';
        return Center(child: Text(hint));
      }

      final maxBubbleW = _isWide
          ? 360.0
          : MediaQuery.sizeOf(context).width * 0.78;

      // reverse: true → 列表从底部开始，新消息/图片加载完成后始终停在最底部；
      // key 随会话变化，切换聊天对象时滚动位置自动重置到底部
      return MouseRegion(
        onEnter: (_) {
          if (_isWide && mounted) _messageScrollbarHovered.value = true;
        },
        onExit: (_) {
          if (_isWide && mounted) _messageScrollbarHovered.value = false;
        },
        child: Obx(
          () => Scrollbar(
            controller: _messageScrollController,
            thumbVisibility: _isWide && _messageScrollbarHovered.value,
            child: ListView.builder(
              controller: _messageScrollController,
              key: ValueKey(friendId),
              reverse: true,
              padding: EdgeInsets.all(_isWide ? 16 : 12),
              itemCount:
                  visibleMessages.length + (chat.historyHasMore.value ? 1 : 0),
              itemBuilder: (context, index) {
                if (index == visibleMessages.length) {
                  return Obx(() {
                    if (!chat.historyHasMore.value)
                      return const SizedBox.shrink();
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: chat.historyLoading.value
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : TextButton.icon(
                                onPressed: chat.loadOlderHistory,
                                icon: const Icon(Icons.history, size: 18),
                                label: const Text('加载更早消息'),
                              ),
                      ),
                    );
                  });
                }
                final item =
                    visibleMessages[visibleMessages.length - 1 - index];
                final mine = item.isMine(chat.username.value);

                final isGroupChat =
                    friendId == groupPeerId || friendId.startsWith('grp_');
                // Windows desktop uses a stable, high-contrast WeChat-like bubble palette.
                // Other platforms retain their existing theme-driven colors.
                final windowsDesktop = DesktopWindowTheme.isWindowsDesktop;
                final bubbleBackground = windowsDesktop
                    ? (mine ? const Color(0xFF95EC69) : const Color(0xFFF0F0F0))
                    : (mine
                          ? const Color(0xFF07C160)
                          : (dark ? const Color(0xFF2C2C2E) : Colors.white));
                final bubbleForeground = windowsDesktop
                    ? const Color(0xFF1F2329)
                    : (mine
                          ? const Color(0xFF102015)
                          : Theme.of(context).colorScheme.onSurface);
                final bubble = Container(
                  constraints: BoxConstraints(maxWidth: maxBubbleW),
                  padding: EdgeInsets.all(_isWide ? 11 : 10),
                  decoration: BoxDecoration(
                    color: bubbleBackground,
                    borderRadius: BorderRadius.circular(_isWide ? 8 : 6),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_isWide) ...[
                        Text(
                          mine ? '我' : item.from,
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: windowsDesktop
                                    ? const Color(0xFF667085)
                                    : null,
                              ),
                        ),
                        const SizedBox(height: 4),
                      ] else if (isGroupChat && !mine) ...[
                        Text(
                          _mobileDisplayName(item.from),
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF888888),
                          ),
                        ),
                        const SizedBox(height: 4),
                      ],
                      DefaultTextStyle.merge(
                        style: TextStyle(color: bubbleForeground),
                        child: IconTheme.merge(
                          data: IconThemeData(color: bubbleForeground),
                          child: MessageContent(
                            item: item,
                            token: chat.token.value,
                          ),
                        ),
                      ),
                    ],
                  ),
                );

                final actionableBubble = GestureDetector(
                  onLongPress: () => _confirmDeleteMessage(item),
                  onSecondaryTap: () => _confirmDeleteMessage(item),
                  child: bubble,
                );

                if (_isWide) {
                  return Align(
                    alignment: mine
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: actionableBubble,
                    ),
                  );
                }

                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: mine
                        ? MainAxisAlignment.end
                        : MainAxisAlignment.start,
                    children: [
                      if (!mine) ...[
                        _mobileChatAvatar(_mobileDisplayName(item.from)),
                        const SizedBox(width: 8),
                      ],
                      Flexible(child: actionableBubble),
                      if (mine) ...[
                        const SizedBox(width: 8),
                        _mobileChatAvatar(chat.nickname.value),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
    });
  }

  /// Enter 发送，Shift+Enter 换行（输入法组词时的回车不发送）
  KeyEventResult _onInputKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.enter &&
        !HardwareKeyboard.instance.isShiftPressed &&
        !messageController.value.composing.isValid) {
      send();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _miniCallControl(
    IconData icon,
    String tooltip,
    VoidCallback onPressed,
  ) {
    return Material(
      color: Colors.black.withValues(alpha: 0.62),
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, color: Colors.white, size: 18),
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _callActionButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onPressed,
    required bool wide,
    bool prominent = false,
  }) {
    final diameter = prominent ? (wide ? 62.0 : 58.0) : (wide ? 54.0 : 50.0);
    return SizedBox(
      width: wide ? 92 : 76,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: color,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: SizedBox(
                width: diameter,
                height: diameter,
                child: Icon(
                  icon,
                  color: Colors.white,
                  size: prominent ? 29 : 24,
                ),
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 11),
          ),
        ],
      ),
    );
  }

  /// 输入栏的线性图标按钮（微信样式：无边框、图标居中）
  Widget _composerIconButton(
    IconData icon,
    String tooltip,
    VoidCallback onTap,
  ) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon, size: 26),
      visualDensity: VisualDensity.standard,
    );
  }

  /// 绿色发送按钮（微信样式：有文字时才出现）
  Widget _composerSendButton(bool isWide) {
    return FilledButton(
      onPressed: send,
      style: FilledButton.styleFrom(
        backgroundColor: const Color(0xFF07C160),
        foregroundColor: Colors.white,
        minimumSize: Size(0, isWide ? 42 : 40),
        padding: EdgeInsets.symmetric(horizontal: isWide ? 18 : 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        visualDensity: VisualDensity.standard,
      ),
      child: const Text('发送', style: TextStyle(fontSize: 15)),
    );
  }

  /// 附件宫格动作：图标、文案、回调
  List<(IconData, String, VoidCallback)> get _attachActions => [
    (Icons.image_outlined, '照片', () => _onAttach(MsgKind.image)),
    (Icons.camera_alt_outlined, '拍摄', () {
      _panelOpen.value = false;
      if (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS)) {
        chat.sendVideoFromCamera();
      } else {
        LayerX.toast('拍摄仅支持移动端', context: context);
      }
    }),
    (Icons.videocam_outlined, '视频', () => _onAttach(MsgKind.video)),
    (Icons.insert_drive_file_outlined, '文件', () => _onAttach(MsgKind.file)),
    (Icons.video_call_outlined, '视频通话',
        () => _startCall(chat.selectedFriend.value, true)),
    (Icons.call_outlined, '语音通话',
        () => _startCall(chat.selectedFriend.value, false)),
    (Icons.location_on_outlined, '位置',
        () => LayerX.toast('位置分享暂未开放', context: context)),
    (Icons.card_giftcard_outlined, '红包',
        () => LayerX.toast('红包暂未开放', context: context)),
  ];

  Future<void> _onAttach(MsgKind kind) async {
    _panelOpen.value = false;
    await chat.sendMedia(kind);
  }

  void _startCall(String peer, bool video) {
    _panelOpen.value = false;
    if (peer.isEmpty) {
      LayerX.toast('请先选择一个会话', context: context);
      return;
    }
    chat.startCall(peer, video: video);
  }

  /// 切换扩展面板：再点一次同类型则收起。
  void _togglePanel(String mode) {
    if (_panelOpen.value && _panelMode.value == mode) {
      _panelOpen.value = false;
    } else {
      _panelMode.value = mode;
      _panelOpen.value = true;
    }
  }

  /// 在光标处插入表情。
  void _insertEmoji(String emoji) {
    final text = messageController.text;
    final selection = messageController.selection;
    final isValid = selection.isValid;
    final newText = isValid
        ? text.replaceRange(selection.start, selection.end, emoji)
        : '$text$emoji';
    messageController.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(
        offset: isValid ? selection.start + emoji.length : newText.length,
      ),
    );
  }

  /// 底部扩展面板：附件宫格 / 表情面板（跟随微信，内联展开在输入栏下方）
  Widget _composerPanel(ColorScheme scheme) {
    if (_panelMode.value == 'emoji') {
      const emojis = [
        '🙂', '😀', '😂', '😍', '😎', '😭', '😡', '👍',
        '👎', '🙏', '🎉', '❤️', '🔥', '😄', '🤔', '😅',
        '😴', '🤝', '💪', '🌹', '☕', '✅', '❓', '✨',
      ];
      return Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: GridView.count(
          crossAxisCount: 8,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: 1.2,
          children: [
            for (final e in emojis)
              InkWell(
                onTap: () => _insertEmoji(e),
                borderRadius: BorderRadius.circular(10),
                child: Center(child: Text(e, style: const TextStyle(fontSize: 24))),
              ),
          ],
        ),
      );
    }

    final actions = _attachActions;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: GridView.count(
        crossAxisCount: 4,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        // 单元格高度略大于内容高度，避免小屏设备出现
        // "BOTTOM OVERFLOWED" 溢出提示。
        childAspectRatio: 1.05,
        mainAxisSpacing: 8,
        crossAxisSpacing: 10,
        children: [
          for (final a in actions)
            InkWell(
              onTap: a.$3,
              borderRadius: BorderRadius.circular(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.start,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(a.$1, size: 24, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    height: 15,
                    child: Text(
                      a.$2,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.2,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 切换会话时清空输入框（草稿不跨会话携带）。
  /// 在 build 里直接 clear 会触发 TextEditingController 的监听导致 build 中 setState，
  /// 所以推到下一帧再清。
  void _syncComposerWithConversation() {
    final id = chat.selectedFriend.value;
    if (_composerConversationId == id) return;
    _composerConversationId = id;
    if (messageController.text.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && messageController.text.isNotEmpty) {
        messageController.clear();
      }
    });
  }

  Widget messageInput() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isWide = _isWide;
    final windowsDesktop = DesktopWindowTheme.isWindowsDesktop;

    return Rx(() {
      // 切到别的会话时，把上一个人没发出去的内容清掉。
      _syncComposerWithConversation();
      final hasText = _hasText.value;
      final panelOpen = _panelOpen.value;

      return Container(
        color: windowsDesktop
            ? DesktopWindowTheme.conversationContentColor
            : Colors.transparent,
        child: SafeArea(
          top: false,
          child: Container(
            decoration: BoxDecoration(
              color: windowsDesktop
                  ? DesktopWindowTheme.conversationContentColor
                  : scheme.surface,
            ),
            padding: EdgeInsets.fromLTRB(
              isWide ? 16 : 10,
              isWide ? 10 : 8,
              isWide ? 16 : 10,
              8,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // 左：语音 / 键盘切换
                    _composerIconButton(
                      voiceMode.value
                          ? Icons.keyboard_alt_outlined
                          : Icons.volume_up_rounded,
                      voiceMode.value ? '切换为文字输入' : '切换为语音输入',
                      () {
                        voiceMode.value = !voiceMode.value;
                        _panelOpen.value = false;
                      },
                    ),
                    const SizedBox(width: 6),
                    // 中：输入框 / 按住说话
                    Expanded(
                      child: voiceMode.value
                          ? voiceHoldButton()
                          : Focus(
                              onKeyEvent: _onInputKey,
                              child: TextField(
                                controller: messageController,
                                minLines: isWide ? 3 : 1,
                                maxLines: isWide ? 5 : 4,
                                // 输入区底色是浅色（conversationContentColor），
                                // 文字必须显式给深色，否则深底深字看不见。
                                style: windowsDesktop
                                    ? const TextStyle(
                                        fontSize: 13.5,
                                        height: 1.5,
                                        color: Color(0xFF202124),
                                      )
                                    : null,
                                cursorColor: windowsDesktop
                                    ? const Color(0xFF07C160)
                                    : null,
                                decoration: InputDecoration(
                                  hintText: isWide
                                      ? 'Enter 发送，Shift+Enter 换行'
                                      : '输入消息...',
                                  hintStyle: windowsDesktop
                                      ? const TextStyle(
                                          fontSize: 13.5,
                                          color: Color(0xFF8A9199),
                                        )
                                      : null,
                                  filled: true,
                                  fillColor: windowsDesktop
                                      ? DesktopWindowTheme.conversationContentColor
                                      : scheme.surfaceContainerHighest,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide.none,
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide.none,
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide.none,
                                  ),
                                  isDense: true,
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: isWide ? 10 : 9,
                                  ),
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(width: 6),
                    // 右：表情 + 加号；有文字时换成绿色发送按钮
                    if (!voiceMode.value && hasText)
                      _composerSendButton(isWide)
                    else ...[
                      _composerIconButton(
                        Icons.emoji_emotions_outlined,
                        '表情',
                        () => _togglePanel('emoji'),
                      ),
                      _composerIconButton(
                        Icons.add_rounded,
                        '更多',
                        () => _togglePanel('attach'),
                      ),
                    ],
                  ],
                ),
                // 上传中提示
                Obx(
                  () => chat.uploading.value
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 6),
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2.5),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                if (panelOpen) _composerPanel(scheme),
              ],
            ),
          ),
        ),
      );
    });
  }

  /// 按住录音，松开发送，上滑取消（接近微信质感）
  Widget voiceHoldButton() {
    final scheme = Theme.of(context).colorScheme;

    return Obx(() {
      final rec = chat.recording.value;
      final cancel = chat.cancelling.value;

      // 颜色与文字（微信风格）
      Color bg;
      Color fg;
      String text;
      if (!rec) {
        bg = scheme.surfaceContainerHighest;
        fg = scheme.onSurface;
        text = '按住 说话';
      } else if (cancel) {
        bg = const Color(0xFFE64340); // 微信红
        fg = Colors.white;
        text = '松开手指，取消发送';
      } else {
        bg = const Color(0xFF07C160); // 微信绿
        fg = Colors.white;
        text = '松开 结束';
      }

      return Listener(
        onPointerDown: (e) {
          _downY = e.position.dy;
          // 触感反馈
          HapticFeedback.mediumImpact();
          chat.startRecording();
        },
        onPointerMove: (e) {
          if (chat.recording.value) {
            final up = (_downY - e.position.dy) > 70;
            if (up != chat.cancelling.value) {
              // 进入/离开取消区时再给一次轻触感
              HapticFeedback.selectionClick();
              chat.cancelling.value = up;
            }
          }
        },
        onPointerUp: (_) => chat.stopRecording(),
        onPointerCancel: (_) {
          chat.cancelling.value = true;
          chat.stopRecording();
        },
        child: AnimatedScale(
          scale: rec ? 0.97 : 1.0,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            width: double.infinity,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
              boxShadow: rec
                  ? [
                      BoxShadow(
                        color: bg.withValues(alpha: 0.35),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            child: Text(
              text,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: fg,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
      );
    });
  }

  /// 按住录音，松开发送，上滑取消
  Widget voiceHoldButton111() {
    final scheme = Theme.of(context).colorScheme;

    return Obx(() {
      final rec = chat.recording.value;
      final cancel = chat.cancelling.value;
      final sec = chat.recordSeconds.value;

      final color = !rec
          ? scheme.surfaceContainerHighest
          : cancel
          ? Colors.red.shade300
          : scheme.primaryContainer;
      final text = !rec
          ? '按住 说话'
          : cancel
          ? '松开 取消发送'
          : '录音中 $sec″  ·  松开发送，上滑取消';

      return Listener(
        onPointerDown: (e) {
          _downY = e.position.dy;
          chat.startRecording();
        },
        onPointerMove: (e) {
          if (chat.recording.value) {
            chat.cancelling.value = (_downY - e.position.dy) > 60;
          }
        },
        onPointerUp: (_) => chat.stopRecording(),
        onPointerCancel: (_) {
          chat.cancelling.value = true;
          chat.stopRecording();
        },
        child: Container(
          width: double.infinity,
          height: _isWide ? 76 : 64,
          margin: const EdgeInsets.only(bottom: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(_isIOS ? 14 : 8),
          ),
          child: Text(text, style: TextStyle(fontSize: _isWide ? 16 : 15)),
        ),
      );
    });
  }

  void _showSettingsDialog() {
    LayerX.dialog<void>(
      builder: (dialogContext) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
        child: AlertDialog(
          backgroundColor: DesktopWindowTheme.isWindowsDesktop
              ? DesktopWindowTheme.conversationContentColor
              : Theme.of(context).dialogBackgroundColor,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Row(
            children: [
              Icon(Icons.settings_rounded, color: Color(0xFF07C160)),
              SizedBox(width: 10),
              Text('设置'),
            ],
          ),
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          content: SizedBox(
            width: (MediaQuery.sizeOf(context).width - 80)
                .clamp(0.0, 360.0)
                .toDouble(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!_isDesktopPlatform)
                  Rx(() {
                    final mode = AppThemeController.mode;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const ListTile(
                          leading: Icon(
                            Icons.palette_outlined,
                            color: Color(0xFF07C160),
                          ),
                          title: Text('外观'),
                          subtitle: Text('选择应用主题'),
                        ),
                        for (final option in ThemeMode.values)
                          ListTile(
                            dense: true,
                            leading: Icon(
                              mode == option
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_off,
                              color: mode == option
                                  ? const Color(0xFF07C160)
                                  : Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                            ),
                            title: Text(AppThemeController.label(option)),
                            selected: mode == option,
                            onTap: () {
                              if (mode == option) return;
                              LayerX.dismiss<void>(dialogContext);
                              unawaited(AppThemeController.setMode(option));
                            },
                          ),
                      ],
                    );
                  }),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(
                    Icons.videocam_outlined,
                    color: Color(0xFF07C160),
                  ),
                  title: const Text('视频检测'),
                  subtitle: const Text('检测摄像头设备并预览画面'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    LayerX.dismiss<void>(dialogContext);
                    _showCameraPreview();
                  },
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(Icons.logout_rounded, color: Colors.red),
                  title: const Text('退出登录'),
                  subtitle: const Text('清除本机登录状态并返回登录页'),
                  onTap: () async {
                    final confirmed = await LayerX.confirm(
                      '退出后需要重新输入账号和密码登录。',
                      context: context,
                      title: '确认退出登录？',
                      yesText: '退出登录',
                      noText: '取消',
                    );
                    if (confirmed == true) {
                      LayerX.dismiss<void>(dialogContext);
                      await _logout();
                    }
                  },
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => LayerX.dismiss<void>(dialogContext),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
  }

  void _showProfileDialog() {
    LayerX.custom<void>(
      Builder(
        builder: (dialogContext) => Obx(() {
          final theme = Theme.of(dialogContext);
          final nickname = chat.nickname.value.trim().isEmpty
              ? chat.username.value
              : chat.nickname.value;
          final initial = nickname.isEmpty
              ? '?'
              : String.fromCharCode(nickname.runes.first);
          return AlertDialog(
            backgroundColor: DesktopWindowTheme.isWindowsDesktop
                ? DesktopWindowTheme.conversationContentColor
                : theme.dialogBackgroundColor,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(
                color: theme.dividerColor.withValues(alpha: 0.6),
              ),
            ),
            title: const Text('个人资料'),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 36,
                    backgroundColor: theme.colorScheme.primaryContainer,
                    child: Text(
                      initial,
                      style: TextStyle(
                        color: theme.colorScheme.onPrimaryContainer,
                        fontSize: 28,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    nickname,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 18),
                  _profileInfoRow('用户 ID', chat.username.value),
                  _profileInfoRow(
                    '连接状态',
                    chat.connected.value ? '在线 · 已连接' : '未连接',
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: chat.username.value));
                  LayerX.toast('用户 ID 已复制', context: dialogContext);
                },
                child: const Text('复制用户 ID'),
              ),
              TextButton(
                onPressed: () => LayerX.dismiss<void>(dialogContext),
                child: const Text('关闭'),
              ),
            ],
          );
        }),
      ),
      barrierDismissible: true,
    );
  }

  Widget _profileInfoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? '—' : value,
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }

  /// Windows 微信式通讯录侧栏：新的朋友、群聊和好友列表。
  /// 版式对齐微信桌面端：标题居中、搜索框圆角浅灰、
  /// 整列不画分割线，靠留白和行内悬停/选中底色区分层次。
  Widget _desktopContactsPanel() {
    return Column(
      children: [
        // 标题居中，并且不再画底部横线
        SizedBox(
          height: 52,
          child: Center(
            child: Text(
              '通讯录',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
                color: DesktopWindowTheme.isWindowsDesktop
                    ? const Color(0xFF1A1A1A)
                    : null,
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
          child: SizedBox(
            height: 32,
            child: TextField(
              controller: _mobileSearchController,
              onChanged: (value) => _mobileSearchQuery.value = value,
              style: const TextStyle(fontSize: 13, color: Color(0xFF202124)),
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                hintText: '搜索联系人',
                hintStyle: const TextStyle(
                  fontSize: 13,
                  color: Color(0xFF9AA0A6),
                ),
                prefixIcon: const Icon(
                  Icons.search,
                  size: 17,
                  color: Color(0xFF9AA0A6),
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 34,
                  minHeight: 32,
                ),
                isDense: true,
                filled: true,
                fillColor: DesktopWindowTheme.isWindowsDesktop
                    ? DesktopWindowTheme.conversationContentColor
                    : Theme.of(context).inputDecorationTheme.fillColor,
                contentPadding: const EdgeInsets.symmetric(vertical: 6),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(
                    color: Theme.of(
                      context,
                    ).colorScheme.primary.withValues(alpha: 0.5),
                  ),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: Obx(() {
            final query = _mobileSearchQuery.value.trim().toLowerCase();
            final friends = chat.friends.where((friend) {
              final name = (friend['nickname'] ?? friend['user_id'])
                  .toString()
                  .toLowerCase();
              final id = friend['user_id'].toString().toLowerCase();
              return query.isEmpty ||
                  name.contains(query) ||
                  id.contains(query);
            }).toList();
            return MouseRegion(
              onEnter: (_) {
                if (mounted) _contactsScrollbarHovered.value = true;
              },
              onExit: (_) {
                if (mounted) _contactsScrollbarHovered.value = false;
              },
              child: Obx(
                () => Scrollbar(
                  controller: _contactsScrollController,
                  thumbVisibility: _contactsScrollbarHovered.value,
                  child: ListView(
                    controller: _contactsScrollController,
                    // 允许阴影画到行外，不被列表边界裁掉
                    clipBehavior: Clip.none,
                    children: [
                      // 「新的朋友」：微信里就是一个普通行，没有箭头、没有下划线
                      _DesktopContactRow(
                        leading: const CircleAvatar(
                          radius: 20,
                          backgroundColor: Color(0xFFFA9D3B),
                          child: Icon(
                            Icons.person_add_alt_1_rounded,
                            color: Colors.white,
                            size: 22,
                          ),
                        ),
                        title: const Text(
                          '新的朋友',
                          style: TextStyle(
                            fontSize: 14,
                            color: Color(0xFF202124),
                          ),
                        ),
                        trailing: chat.pendingRequests.isEmpty
                            ? null
                            : _mobileUnreadBadge(chat.pendingRequests.length),
                        // 停在这一行时保持「选中」状态，和好友行一致
                        selected: _desktopContactsSection.value == 'requests',
                        onTap: () => _desktopContactsSection.value = 'requests',
                      ),
                      // 分组标题：浅灰小字，不参与悬停，点一下切到好友分组
                      _DesktopSectionHeader(
                        text: '我的好友',
                        onTap: () =>
                            _desktopContactsSection.value = 'friends',
                      ),
                      if (friends.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 26),
                          child: Text(
                            '暂无匹配的好友',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: Color(0xFFAAAAAA),
                            ),
                          ),
                        ),
                      ...friends.map((friend) {
                        final id = friend['user_id'].toString();
                        final name = (friend['nickname'] ?? id).toString();
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onSecondaryTapDown: (details) async {
                            final action = await showMenu<String>(
                              context: context,
                              position: RelativeRect.fromLTRB(
                                details.globalPosition.dx,
                                details.globalPosition.dy,
                                details.globalPosition.dx,
                                details.globalPosition.dy,
                              ),
                              items: const [
                                PopupMenuItem<String>(
                                  value: 'remove',
                                  child: Text('删除联系人'),
                                ),
                              ],
                            );
                            if (action != 'remove' || !mounted) return;
                            final confirmed = await LayerX.confirm(
                              '解除后，你和“$name”将不再是好友。聊天记录不会自动删除。是否继续？',
                              context: context,
                              title: '删除联系人？',
                              yesText: '删除',
                              noText: '取消',
                              barrierDismissible: true,
                            );
                            if (confirmed == true) {
                              chat.removeFriend(id);
                              _desktopContactProfileId.value = null;
                            }
                          },
                          child: _DesktopContactRow(
                          leading: _mobileAvatar(
                            name,
                            radius: 20,
                            avatarUrl: friend['avatar_url']?.toString(),
                          ),
                          title: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              color: Color(0xFF202124),
                            ),
                          ),
                          subtitle: Text(
                            id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFF999999),
                            ),
                          ),
                          trailing: Icon(
                            Icons.circle,
                            size: 8,
                            color: friend['online'] == true
                                ? const Color(0xFF07C160)
                                : const Color(0xFFD9D9D9),
                          ),
                          // 选中是唯一的：只有停在好友分区时，才可能高亮某一位好友，
                          // 否则「新的朋友」和某位好友会同时亮起来。
                          selected:
                              _desktopContactsSection.value == 'friends' &&
                              _desktopContactProfileId.value == id,
                          onTap: () {
                            _desktopContactsSection.value = 'friends';
                            _desktopContactProfileId.value = id;
                            _mobileSearchQuery.value = '';
                            _mobileSearchController.clear();
                          },
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ),
            );
          }),
        ),
      ],
    );
  }

  void _showFriendRequestsDialog() {
    LayerX.custom<void>(
      Builder(
        builder: (dialogContext) => Dialog(
          child: SizedBox(
            width: 520,
            height: 480,
            child: Obx(() {
              final requests = chat.pendingRequests
                  .map((request) => request)
                  .toList(growable: false);
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 18, 12, 14),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.person_add_alt_1_rounded,
                          color: Color(0xFFE65A4F),
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            '新的朋友',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (requests.isNotEmpty)
                          _mobileUnreadBadge(requests.length),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: () => LayerX.dismiss<void>(dialogContext),
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: requests.isEmpty
                        ? const Center(
                            child: Text(
                              '暂无待处理的好友申请',
                              style: TextStyle(color: Color(0xFF999999)),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.all(14),
                            itemCount: requests.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1, indent: 68),
                            itemBuilder: (context, index) {
                              final request = requests[index];
                              final id = request['user_id']?.toString() ?? '';
                              final name = (request['nickname'] ?? id)
                                  .toString();
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
                                child: Row(
                                  children: [
                                    _mobileAvatar(name, radius: 23),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            name,
                                            style: const TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            id,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: Color(0xFF999999),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    OutlinedButton(
                                      onPressed: id.isEmpty
                                          ? null
                                          : () => chat.rejectFriendRequest(id),
                                      child: const Text('拒绝'),
                                    ),
                                    const SizedBox(width: 8),
                                    FilledButton(
                                      onPressed: id.isEmpty
                                          ? null
                                          : () => chat.acceptFriendRequest(id),
                                      child: const Text('接受'),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }

  /// 右侧内容区底色（Windows 用会话区底色，其它平台用 scaffold 底色）。
  Color get _desktopContentBackground => DesktopWindowTheme.isWindowsDesktop
      ? DesktopWindowTheme.conversationContentColor
      : Theme.of(context).scaffoldBackgroundColor;

  /// 内容区主文字色：按实际底色的明暗取，白/浅底给近黑，深底给浅灰。
  Color get _onDesktopContent =>
      ThemeData.estimateBrightnessForColor(_desktopContentBackground) ==
          Brightness.dark
      ? const Color(0xFFEDEDED)
      : const Color(0xFF191919);

  /// 内容区次要文字色（对应微信的 #7F7F7F 灰）。
  Color get _onDesktopContentSecondary =>
      ThemeData.estimateBrightnessForColor(_desktopContentBackground) ==
          Brightness.dark
      ? const Color(0xFF9A9A9A)
      : const Color(0xFF7F7F7F);

  /// 内容区分割线 / 描边色。
  Color get _onDesktopContentDivider =>
      ThemeData.estimateBrightnessForColor(_desktopContentBackground) ==
          Brightness.dark
      ? const Color(0xFF3A3A3A)
      : const Color(0xFFEDEDED);

  /// 微信式好友资料页：选择好友后先展示资料，再由用户决定发消息或通话。
  Widget _desktopContactsCollection(
    String title,
    List<Widget> items,
    String empty,
  ) {
    final background = _desktopContentBackground;
    final titleColor = _onDesktopContent;
    final emptyColor = _onDesktopContentSecondary;

    return Container(
      color: background,
      alignment: Alignment.topCenter,
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 56),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontFamilyFallback: _weChatFontFallback,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      height: 1.4,
                      color: titleColor,
                    ),
                  ),
                  const Divider(height: 32),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        empty,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamilyFallback: _weChatFontFallback,
                          fontSize: 14,
                          height: 1.4,
                          color: emptyColor,
                        ),
                      ),
                    )
                  else
                    ...items,
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _desktopGroupContactCard({
    required String name,
    required String description,
    required VoidCallback onEnter,
  }) {
    // 卡片底色保持白色，文字按“底色明暗”取色：白底就是微信那种近黑字；
    // 以后把底色换成深色，也会自动转成浅色字，不会白字压白底。
    final cardColor = Colors.white;
    final darkCard =
        ThemeData.estimateBrightnessForColor(cardColor) == Brightness.dark;
    final onCard =
        darkCard ? const Color(0xFFEDEDED) : const Color(0xFF191919);
    final onCardSecondary =
        darkCard ? const Color(0xFF9A9A9A) : const Color(0xFF7F7F7F);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            _mobileAvatar(name, group: true, radius: 25),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamilyFallback: _weChatFontFallback,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      height: 1.4,
                      color: onCard,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    description,
                    style: TextStyle(
                      fontFamilyFallback: _weChatFontFallback,
                      fontSize: 12,
                      height: 1.4,
                      color: onCardSecondary,
                    ),
                  ),
                ],
              ),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF07C160),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
              ),
              onPressed: onEnter,
              child: Text(
                '进入群聊',
                style: TextStyle(
                  fontFamilyFallback: _weChatFontFallback,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _desktopContactProfile() {
    return Obx(() {
      final section = _desktopContactsSection.value;
      if (section == 'requests')
        return _desktopContactsCollection(
          '新的朋友',
          chat.pendingRequests.map((request) {
            final id = (request['user_id'] ?? '').toString();
            final name = (request['nickname'] ?? id).toString();
            return ListTile(
              leading: _mobileAvatar(name),
              title: Text(
                name,
                style: TextStyle(
                  fontFamilyFallback: _weChatFontFallback,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  height: 1.4,
                  color: _onDesktopContent,
                ),
              ),
              subtitle: Text(
                id,
                style: TextStyle(
                  fontFamilyFallback: _weChatFontFallback,
                  fontSize: 12,
                  height: 1.4,
                  color: _onDesktopContentSecondary,
                ),
              ),
              trailing: Wrap(
                children: [
                  TextButton(
                    onPressed: () => chat.acceptFriendRequest(id),
                    child: Text(
                      '接受',
                      style: TextStyle(
                        fontFamilyFallback: _weChatFontFallback,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: const Color(0xFF07C160),
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => chat.rejectFriendRequest(id),
                    child: Text(
                      '拒绝',
                      style: TextStyle(
                        fontFamilyFallback: _weChatFontFallback,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: _onDesktopContentSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
          '暂无新的好友申请',
        );
      if (section == 'groups')
        return _desktopContactsCollection('群聊', [
          _desktopGroupContactCard(
            name: chat.publicGroupName.value,
            description: '公共群聊',
            onEnter: () {
              chat.selectGroup();
              _desktopTab.value = 0;
            },
          ),
          ...chat.privateGroups.value.map((group) {
            final id = (group['group_id'] ?? '').toString();
            final name = (group['name'] ?? id).toString();
            return _desktopGroupContactCard(
              name: name,
              description: '私有群聊',
              onEnter: () {
                chat.selectFriend(id);
                _desktopTab.value = 0;
              },
            );
          }),
        ], '暂无群聊');
      final id = _desktopContactProfileId.value;
      if (id == null || id.isEmpty) {
        return Center(
          child: Text(
            '选择一个联系人查看资料',
            style: TextStyle(
              fontFamilyFallback: _weChatFontFallback,
              fontSize: 14,
              height: 1.4,
              color: _onDesktopContentSecondary,
            ),
          ),
        );
      }

      final matches = chat.friends.where(
        (friend) => friend['user_id'].toString() == id,
      );
      if (matches.isEmpty) {
        return Center(
          child: Text(
            '该好友资料暂不可用',
            style: TextStyle(
              fontFamilyFallback: _weChatFontFallback,
              fontSize: 14,
              height: 1.4,
              color: _onDesktopContentSecondary,
            ),
          ),
        );
      }

      final friend = matches.first;
      final name = (friend['nickname'] ?? id).toString();
      final online = friend['online'] == true;

      return Container(
        color: _desktopContentBackground,
        alignment: Alignment.topCenter,
        child: MouseRegion(
          onEnter: (_) {
            if (mounted) _contactProfileScrollbarHovered.value = true;
          },
          onExit: (_) {
            if (mounted) _contactProfileScrollbarHovered.value = false;
          },
          child: Obx(
            () => Scrollbar(
              controller: _contactProfileScrollController,
              thumbVisibility: _contactProfileScrollbarHovered.value,
              child: SingleChildScrollView(
                controller: _contactProfileScrollController,
                padding: const EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 56,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _mobileAvatar(
                            name,
                            radius: 42,
                            avatarUrl: friend['avatar_url']?.toString(),
                          ),
                          const SizedBox(width: 22),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  style: TextStyle(
                                    fontFamilyFallback: _weChatFontFallback,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                    height: 1.25,
                                    color: _onDesktopContent,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'GroupIM ID：$id',
                                  style: TextStyle(
                                    fontFamilyFallback: _weChatFontFallback,
                                    fontSize: 14,
                                    height: 1.4,
                                    color: _onDesktopContentSecondary,
                                  ),
                                ),
                                const SizedBox(height: 9),
                                Row(
                                  children: [
                                    Icon(
                                      Icons.circle,
                                      size: 9,
                                      color: online
                                          ? const Color(0xFF07C160)
                                          : _onDesktopContentSecondary,
                                    ),
                                    const SizedBox(width: 7),
                                    Text(
                                      online ? '在线' : '离线',
                                      style: TextStyle(
                                        fontFamilyFallback: _weChatFontFallback,
                                        fontSize: 12,
                                        height: 1.4,
                                        color: _onDesktopContentSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 34),
                      Divider(color: _onDesktopContentDivider),
                      const SizedBox(height: 18),
                      Text(
                        '个人信息',
                        style: TextStyle(
                          fontFamilyFallback: _weChatFontFallback,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: _onDesktopContentSecondary,
                        ),
                      ),
                      const SizedBox(height: 18),
                      _desktopProfileInfoRow('昵称', name),
                      _desktopProfileInfoRow('GroupIM ID', id),
                      _desktopProfileInfoRow('状态', online ? '在线' : '离线'),
                      if ((friend['gender'] ?? '').toString().isNotEmpty)
                        _desktopProfileInfoRow(
                          '性别',
                          friend['gender'].toString(),
                        ),
                      if ((friend['region'] ?? '').toString().isNotEmpty)
                        _desktopProfileInfoRow(
                          '地区',
                          friend['region'].toString(),
                        ),
                      if ((friend['signature'] ?? '').toString().isNotEmpty)
                        _desktopProfileInfoRow(
                          '个性签名',
                          friend['signature'].toString(),
                        ),
                      const SizedBox(height: 42),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF07C160),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 14,
                              ),
                            ),
                            onPressed: () {
                              chat.selectFriend(id);
                              _desktopTab.value = 0;
                            },
                            icon: const Icon(
                              Icons.chat_bubble_outline,
                              size: 19,
                            ),
                            label: const Text('发信息'),
                          ),
                          const SizedBox(width: 14),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _onDesktopContent,
                              disabledForegroundColor:
                                  _onDesktopContentSecondary,
                              side: BorderSide(
                                color: _onDesktopContentDivider,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 14,
                              ),
                            ),
                            onPressed: online ? () => chat.startCall(id) : null,
                            icon: const Icon(Icons.call_outlined, size: 19),
                            label: const Text('语音通话'),
                          ),
                          const SizedBox(width: 14),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _onDesktopContent,
                              disabledForegroundColor:
                                  _onDesktopContentSecondary,
                              side: BorderSide(
                                color: _onDesktopContentDivider,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 14,
                              ),
                            ),
                            onPressed: online
                                ? () => chat.startCall(id, video: true)
                                : null,
                            icon: const Icon(Icons.videocam_outlined, size: 19),
                            label: const Text('视频通话'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _desktopProfileInfoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(
                fontFamilyFallback: _weChatFontFallback,
                fontSize: 12,
                height: 1.4,
                color: _onDesktopContentSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontFamilyFallback: _weChatFontFallback,
                fontSize: 14,
                height: 1.4,
                color: _onDesktopContent,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget friendPanel() {
    return Column(
      children: [
        Expanded(
          child: Obx(() {
            final selectedId = chat.selectedFriend.value;
            final groupSelected = selectedId == groupPeerId;
            final unreadMap = chat.unread.value;
            final query = _desktopConversationSearchQuery.value
                .trim()
                .toLowerCase();
            final visibleFriends = chat.conversationFriends.where((friend) {
              if (query.isEmpty) return true;
              final name = (friend['nickname'] ?? '').toString().toLowerCase();
              final id = (friend['user_id'] ?? '').toString().toLowerCase();
              return name.contains(query) || id.contains(query);
            }).toList();
            final visibleGroups = chat.privateGroups.where((group) {
              if (query.isEmpty) return true;
              final name = (group['name'] ?? '').toString().toLowerCase();
              final id = (group['group_id'] ?? '').toString().toLowerCase();
              return name.contains(query) || id.contains(query);
            }).toList();
            final visibleInvites = chat.groupInvites.where((invite) {
              if (query.isEmpty) return true;
              final name = (invite['name'] ?? '').toString().toLowerCase();
              final id = (invite['group_id'] ?? '').toString().toLowerCase();
              final from = (invite['from_id'] ?? '').toString().toLowerCase();
              return name.contains(query) ||
                  id.contains(query) ||
                  from.contains(query);
            }).toList();
            final showPublicGroup = query.isEmpty ||
                '公共群聊'.contains(query) ||
                '所有在线用户可见'.contains(query);

            return MouseRegion(
              onEnter: (_) {
                if (mounted) _conversationScrollbarHovered.value = true;
              },
              onExit: (_) {
                if (mounted) _conversationScrollbarHovered.value = false;
              },
              child: Obx(
                () => Scrollbar(
                  controller: _conversationScrollController,
                  thumbVisibility: _conversationScrollbarHovered.value,
                  child: ListView(
                    controller: _conversationScrollController,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 38,
                                child: TextField(
                                  controller:
                                      _desktopConversationSearchController,
                                  onChanged: (value) =>
                                      _desktopConversationSearchQuery.value =
                                          value,
                                  style: const TextStyle(
                                    color: Color(0xFF202124),
                                    fontSize: 13,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: '搜索',
                                    hintStyle: const TextStyle(
                                      color: Color(0xFF8993A3),
                                      fontSize: 13,
                                    ),
                                    prefixIcon: const Icon(
                                      Icons.search,
                                      size: 18,
                                      color: Color(0xFF8993A3),
                                    ),
                                    suffixIcon:
                                        _desktopConversationSearchQuery.value
                                                .isEmpty
                                            ? null
                                            : IconButton(
                                                tooltip: '清空搜索',
                                                padding: EdgeInsets.zero,
                                                onPressed: () {
                                                  _desktopConversationSearchController
                                                      .clear();
                                                  _desktopConversationSearchQuery
                                                      .value = '';
                                                },
                                                icon: const Icon(
                                                  Icons.close,
                                                  size: 16,
                                                ),
                                              ),
                                    filled: true,
                                    fillColor: DesktopWindowTheme
                                        .conversationContentColor,
                                    contentPadding:
                                        const EdgeInsets.symmetric(
                                          vertical: 0,
                                          horizontal: 10,
                                        ),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                      borderSide: BorderSide.none,
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                      borderSide: BorderSide.none,
                                    ),
                                    focusedBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(8),
                                      borderSide: BorderSide(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary
                                            .withValues(alpha: 0.55),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            PopupMenuButton<String>(
                              tooltip: '添加或创建',
                              color: _menuBackground,
                              elevation: 8,
                              shape: _menuShape,
                              onSelected: (action) {
                                if (action == 'friend') {
                                  _showAddFriendDialog();
                                } else if (action == 'group') {
                                  _showCreateGroupDialog();
                                } else if (action == 'refresh') {
                                  chat.requestOnlineList();
                                }
                              },
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  value: 'friend',
                                  child: _desktopMenuItem(
                                    Icons.person_add_alt_1,
                                    '添加朋友',
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'group',
                                  child: _desktopMenuItem(
                                    Icons.groups_outlined,
                                    '创建群聊',
                                  ),
                                ),
                                PopupMenuItem(
                                  value: 'refresh',
                                  child: _desktopMenuItem(
                                    Icons.refresh,
                                    '刷新列表',
                                  ),
                                ),
                              ],
                              child: const Padding(
                                padding: EdgeInsets.all(8),
                                child: Icon(
                                  Icons.add_circle_outline_rounded,
                                  size: 21,
                                  color: Color(0xFF68717D),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      // 公共群聊
                      if (showPublicGroup) _chatTargetTile(
                        context: context,
                        selected: groupSelected,
                        title: '公共群聊',
                        subtitleWidget: const Text(
                          '所有在线用户可见',
                          style: TextStyle(fontSize: 12),
                        ),
                        leading: const CircleAvatar(
                          radius: 18,
                          backgroundColor: Color(0xFFDCEFE4),
                          child: Icon(
                            Icons.groups,
                            size: 20,
                            color: Color(0xFF16864A),
                          ),
                        ),
                        unreadCount: unreadMap[groupPeerId] ?? 0,
                        onTap: () => _selectAndClose(chat.selectGroup),
                      ),
                      const Divider(height: 1),
                      if (visibleInvites.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                          child: Text(
                            '群组邀请',
                            style: TextStyle(
                              fontFamilyFallback: _weChatFontFallback,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: const Color(0xFF68717D),
                            ),
                          ),
                        ),
                        ...visibleInvites.map((invite) {
                          final id = invite['group_id'].toString();
                          final name = (invite['name'] ?? id).toString();
                          final from = (invite['from_id'] ?? '').toString();
                          return ListTile(
                            dense: true,
                            leading: const Icon(
                              Icons.mark_email_unread_outlined,
                            ),
                            title: Text(
                              name,
                              style: TextStyle(
                                fontFamilyFallback: _weChatFontFallback,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                color: const Color(0xFF202124),
                              ),
                            ),
                            subtitle: Text(
                              '邀请人：$from',
                              style: TextStyle(
                                fontFamilyFallback: _weChatFontFallback,
                                fontSize: 12,
                                color: const Color(0xFF68717D),
                              ),
                            ),
                            trailing: IconButton(
                              tooltip: '接受邀请',
                              onPressed: () => chat.acceptGroupInvite(id),
                              icon: const Icon(Icons.check_circle_outline),
                            ),
                          );
                        }),
                        const Divider(height: 1),
                      ],
                      if (visibleGroups.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '我的私有群组',
                                  style: TextStyle(
                                    fontFamilyFallback: _weChatFontFallback,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: const Color(0xFF68717D),
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: '刷新群组',
                                onPressed: chat.requestPrivateGroups,
                                icon: const Icon(Icons.refresh, size: 18),
                              ),
                            ],
                          ),
                        ),
                        ...visibleGroups.map((group) {
                          final id = group['group_id'].toString();
                          final name = (group['name'] ?? id).toString();
                          final owner = (group['owner_id'] ?? '').toString();
                          final selected = selectedId == id;
                          return _chatTargetTile(
                            context: context,
                            selected: selected,
                            title: name,
                            subtitleWidget: Text(
                              owner == chat.username.value ? '群主' : '私有群组',
                            ),
                            leading: const CircleAvatar(
                              radius: 18,
                              child: Icon(Icons.groups_2_outlined, size: 19),
                            ),
                            unreadCount: unreadMap[id] ?? 0,
                            onTap: () =>
                                _selectAndClose(() => chat.selectFriend(id)),
                            trailing: PopupMenuButton<String>(
                              tooltip: '群组操作',
                              color: _menuBackground,
                              shape: _menuShape,
                              onSelected: (action) {
                                if (action == 'invite') {
                                  _showInviteToGroupDialog(id);
                                } else if (action == 'members') {
                                  _showGroupMembersDialog(id);
                                } else if (action == 'leave') {
                                  chat.leavePrivateGroup(id);
                                }
                              },
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  value: 'members',
                                  child: Text('成员与权限', style: _menuTextStyle),
                                ),
                                PopupMenuItem(
                                  value: 'invite',
                                  child: Text('邀请成员', style: _menuTextStyle),
                                ),
                                PopupMenuItem(
                                  value: 'leave',
                                  child: Text('退出群组', style: _menuTextStyle),
                                ),
                              ],
                            ),
                          );
                        }),
                        const Divider(height: 1),
                      ],
                      if (visibleFriends.isEmpty &&
                          query.isEmpty &&
                          visibleGroups.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(20),
                          child: Text(
                            '暂无好友\n通过右上角添加好友，好友通过申请后会显示在这里',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey, height: 1.6),
                          ),
                        )
                      else
                        ...visibleFriends.map((friend) {
                          final id = friend['user_id'].toString();
                          final name = (friend['nickname'] ?? id).toString();
                          final isOnline = friend['online'] == true;
                          final selected = selectedId == id;
                          final count = unreadMap[id] ?? 0;

                          return _chatTargetTile(
                            context: context,
                            selected: selected,
                            title: name,
                            subtitleWidget: Row(
                              children: [
                                Icon(
                                  Icons.circle,
                                  size: 8,
                                  color: isOnline
                                      ? const Color(0xFF07C160)
                                      : const Color(0xFFB8BEC8),
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  isOnline ? '在线' : '离线',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Color(0xFF68717D),
                                  ),
                                ),
                              ],
                            ),
                            leading: CircleAvatar(
                              radius: 18,
                              child: Text(name.isNotEmpty ? name[0] : '?'),
                            ),
                            unreadCount: count,
                            onTap: () =>
                                _selectAndClose(() => chat.selectFriend(id)),
                            trailing: PopupMenuButton<String>(
                              tooltip: '会话操作',
                              color: _menuBackground,
                              shape: _menuShape,
                              // iconColor: Theme.of(context)
                              //     .colorScheme
                              //     .onSurfaceVariant,
                              iconColor: Colors.black,

                              iconSize: 20,
                              onSelected: (action) async {
                                if (action == 'hide') {
                                  final confirmed = await LayerX.confirm(
                                    '将从消息列表中移除与“$name”的会话。好友仍保留在通讯录中，不会解除好友关系。',
                                    context: context,
                                    title: '从消息列表移除？',
                                    yesText: '移除',
                                    noText: '取消',
                                    barrierDismissible: true,
                                  );
                                  if (confirmed == true) {
                                    await chat.hideConversationLocally(id);
                                  }
                                }
                              },
                              itemBuilder: (_) => [
                                PopupMenuItem(
                                  value: 'hide',
                                  child: Text(
                                    '从消息列表移除',
                                    style: _menuTextStyle,
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                      if (query.isNotEmpty &&
                          !showPublicGroup &&
                          visibleInvites.isEmpty &&
                          visibleGroups.isEmpty &&
                          visibleFriends.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(20),
                          child: Text(
                            '没有找到相关会话',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Color(0xFF8993A3),
                              fontSize: 13,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ),
      ],
    );
  }

  void _showAddFriendDialog() {
    final controller = TextEditingController();
    Map<String, dynamic>? result;
    String? error;
    bool busy = false;
    bool disposed = false;
    var generation = 0;
    LayerX.custom<void>(
      Builder(
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            Future<void> search() async {
              if (busy) return;
              final current = ++generation;
              setDialogState(() {
                busy = true;
                error = null;
                result = null;
              });
              try {
                final user = await chat.searchFriend(controller.text);
                if (!disposed && current == generation)
                  setDialogState(() => result = user);
              } catch (e) {
                if (!disposed && current == generation)
                  setDialogState(
                    () => error = e.toString().replaceFirst('Exception: ', ''),
                  );
              } finally {
                if (!disposed && current == generation)
                  setDialogState(() => busy = false);
              }
            }

            Future<void> add() async {
              final id = result?['user_id']?.toString() ?? '';
              if (id.isEmpty || busy) return;
              setDialogState(() {
                busy = true;
                error = null;
              });
              try {
                await chat.sendVerifiedFriendRequest(id);
                if (!disposed) LayerX.dismiss<void>(dialogContext);
                if (mounted) LayerX.toast('好友申请已发送', context: context);
              } catch (e) {
                if (!disposed)
                  setDialogState(
                    () => error = e.toString().replaceFirst('Exception: ', ''),
                  );
              } finally {
                if (!disposed) setDialogState(() => busy = false);
              }
            }

            final id = result?['user_id']?.toString() ?? '';
            final relation = result?['relation'];
            return Material(
              color: DesktopWindowTheme.isWindowsDesktop
                  ? DesktopWindowTheme.conversationContentColor
                  : Theme.of(context).dialogBackgroundColor,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 560,
                  maxHeight: 760,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('添加好友'),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: 360,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextField(
                              controller: controller,
                              autofocus: true,
                              enabled: !busy,
                              decoration: const InputDecoration(
                                labelText: '微信号 / 用户 ID',
                                hintText: '输入完整的用户 ID',
                              ),
                              onChanged: (_) {
                                generation++;
                                setDialogState(() {
                                  result = null;
                                  error = null;
                                  busy = false;
                                });
                              },
                              onSubmitted: (_) => search(),
                            ),
                            const SizedBox(height: 12),
                            if (busy) const LinearProgressIndicator(),
                            if (error != null)
                              Text(
                                error!,
                                style: const TextStyle(color: Colors.red),
                              ),
                            if (result != null)
                              ListTile(
                                leading: CircleAvatar(
                                  child: Text(
                                    (result!['nickname']
                                                    ?.toString()
                                                    .isNotEmpty ==
                                                true
                                            ? result!['nickname'].toString()
                                            : id)
                                        .substring(0, 1),
                                  ),
                                ),
                                title: Text(
                                  result!['nickname']?.toString() ?? id,
                                ),
                                subtitle: Text('用户 ID：$id'),
                              ),
                            if (relation == 'friend') const Text('你们已经是好友'),
                            if (relation == 'self') const Text('这是你自己'),
                            if (relation == 'incoming')
                              const Text('对方已向你发送好友申请，请在新的朋友中处理'),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          TextButton(
                            onPressed: () => LayerX.dismiss(dialogContext),
                            child: const Text('取消'),
                          ),
                          if (result == null)
                            FilledButton(
                              onPressed: busy ? null : search,
                              child: const Text('搜索'),
                            )
                          else if (relation == 'none')
                            FilledButton(
                              onPressed: busy ? null : add,
                              child: const Text('添加到通讯录'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ).whenComplete(() {
      disposed = true;
      controller.dispose();
    });
  }

  void _showRenameGroupDialog(String groupId, String currentName) {
    final controller = TextEditingController(text: currentName);
    LayerX.custom<void>(
      Builder(
        builder: (dialogContext) => Material(
          color: DesktopWindowTheme.isWindowsDesktop
              ? DesktopWindowTheme.conversationContentColor
              : Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    '修改群聊名称',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    maxLength: 20,
                    decoration: const InputDecoration(
                      hintText: '请输入群聊名称',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Spacer(),
                      TextButton(
                        onPressed: () => LayerX.dismiss<void>(dialogContext),
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: () {
                          final name = controller.text.trim();
                          if (name.isEmpty) return;
                          chat.renamePrivateGroup(groupId, name);
                          LayerX.dismiss<void>(dialogContext);
                        },
                        child: const Text('保存'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ).whenComplete(controller.dispose);
  }

  void _showCreateGroupDialog() {
    final searchController = TextEditingController();
    final nameController = TextEditingController();
    final selectedIds = <String>{};
    var searchText = '';
    var nameManuallyEdited = false;

    String defaultName() {
      final names = selectedIds.take(2).map((id) {
        final friend = chat.friends.firstWhere(
          (item) => item['user_id'] == id,
          orElse: () => {'user_id': id, 'nickname': id},
        );
        return (friend['nickname'] ?? id).toString().trim();
      }).where((name) => name.isNotEmpty).toList();
      return names.isEmpty ? '' : names.join('、').characters.take(20).join();
    }

    void syncDefaultName() {
      if (!nameManuallyEdited) {
        nameController.text = defaultName();
        nameController.selection = TextSelection.fromPosition(
          TextPosition(offset: nameController.text.length),
        );
      }
    }

    Widget buildPicker(
      BuildContext pickerContext,
      StateSetter setPickerState,
      bool desktop,
      VoidCallback close,
    ) {
      final query = searchText.trim().toLowerCase();
      final visibleFriends = chat.friends.where((friend) {
        final id = (friend['user_id'] ?? '').toString();
        final name = (friend['nickname'] ?? id).toString();
        return query.isEmpty ||
            id.toLowerCase().contains(query) ||
            name.toLowerCase().contains(query);
      }).toList();

      Widget friendList() => ListView(
        children: [
          if (visibleFriends.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('没有找到匹配的好友')),
            ),
          ...visibleFriends.map((friend) {
            final id = (friend['user_id'] ?? '').toString();
            final name = (friend['nickname'] ?? id).toString();
            return CheckboxListTile(
              value: selectedIds.contains(id),
              dense: !desktop,
              controlAffinity: ListTileControlAffinity.leading,
              secondary: _mobileAvatar(
                name,
                avatarUrl: friend['avatar_url']?.toString(),
                radius: 18,
              ),
              title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(id, maxLines: 1, overflow: TextOverflow.ellipsis),
              onChanged: (value) => setPickerState(() {
                if (value == true) {
                  selectedIds.add(id);
                } else {
                  selectedIds.remove(id);
                }
                syncDefaultName();
              }),
            );
          }),
        ],
      );

      Widget selectedPanel() => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '已选择 ${selectedIds.length} 位联系人',
            style: const TextStyle(color: Color(0xFF68717D), fontSize: 13),
          ),
          const SizedBox(height: 8),
          if (selectedIds.isEmpty)
            const Text(
              '选择联系人后会显示在这里',
              style: TextStyle(color: Color(0xFF8993A3), fontSize: 12),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: desktop ? 420 : 76),
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: selectedIds.map((id) {
                final friend = chat.friends.firstWhere(
                  (item) => item['user_id'] == id,
                  orElse: () => {'user_id': id, 'nickname': id},
                );
                final name = (friend['nickname'] ?? id).toString();
                return InputChip(
                  avatar: _mobileAvatar(
                    name,
                    avatarUrl: friend['avatar_url']?.toString(),
                    radius: 11,
                  ),
                  label: Text(name),
                  onDeleted: () => setPickerState(() {
                    selectedIds.remove(id);
                    syncDefaultName();
                  }),
                );
                  }).toList(),
                ),
              ),
            ),
        ],
      );

      return Material(
        color: DesktopWindowTheme.isWindowsDesktop
            ? DesktopWindowTheme.conversationContentColor
            : Theme.of(pickerContext).colorScheme.surface,
        borderRadius: BorderRadius.circular(desktop ? 16 : 20),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, desktop ? 16 : 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '发起群聊',
                      style: Theme.of(pickerContext).textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  Text(
                    '已选择 ${selectedIds.length} 人',
                    style: const TextStyle(color: Color(0xFF8993A3), fontSize: 12),
                  ),
                  if (!desktop)
                    IconButton(
                      tooltip: '关闭',
                      onPressed: close,
                      icon: const Icon(Icons.close),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: searchController,
                decoration: const InputDecoration(
                  hintText: '搜索联系人',
                  prefixIcon: Icon(Icons.search),
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) => setPickerState(() {
                  searchText = value;
                }),
              ),
              const SizedBox(height: 12),
              if (desktop)
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: friendList()),
                      const VerticalDivider(width: 16),
                      SizedBox(width: 230, child: selectedPanel()),
                    ],
                  ),
                )
              else ...[
                selectedPanel(),
                const SizedBox(height: 8),
                Expanded(child: friendList()),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: nameController,
                maxLength: 20,
                decoration: const InputDecoration(
                  labelText: '群聊名称',
                  hintText: '默认使用前两位联系人的昵称',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setPickerState(() {
                  nameManuallyEdited = true;
                }),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Spacer(),
                  TextButton(onPressed: close, child: const Text('取消')),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: selectedIds.isEmpty ||
                            nameController.text.trim().isEmpty
                        ? null
                        : () {
                            chat.createPrivateGroup(
                              nameController.text.trim(),
                              memberIds: selectedIds.toList(),
                            );
                            close();
                          },
                    child: Text('完成（${selectedIds.length}）'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    if (_isWide) {
      LayerX.custom<void>(
        Builder(
          builder: (dialogContext) => StatefulBuilder(
            builder: (context, setPickerState) => SizedBox(
              width: 760,
              height: 620,
              child: buildPicker(
                context,
                setPickerState,
                true,
                () => LayerX.dismiss<void>(dialogContext),
              ),
            ),
          ),
        ),
      ).whenComplete(() {
        searchController.dispose();
        nameController.dispose();
      });
    } else {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) => StatefulBuilder(
          builder: (context, setPickerState) => SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.88,
            child: buildPicker(
              context,
              setPickerState,
              false,
              () => Navigator.of(sheetContext).pop(),
            ),
          ),
        ),
      ).whenComplete(() {
        searchController.dispose();
        nameController.dispose();
      });
    }
  }

  Widget _desktopPublicGroupInfoPanel() {
    return Container(
      width: 260,
      decoration: BoxDecoration(
        color: DesktopWindowTheme.isWindowsDesktop
            ? DesktopWindowTheme.conversationPanelColor
            : Theme.of(context).colorScheme.surface,
        border: Border(left: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: Obx(() {
        final paletteColor = DesktopWindowTheme.backgroundColor.value;
        final panelColor = DesktopWindowTheme.conversationPanelColor;
        final panelTextColor = panelColor.computeLuminance() > 0.45
            ? const Color(0xFF202124)
            : const Color(0xFFF2F2F2);
        final panelSecondaryTextColor = panelColor.computeLuminance() > 0.45
            ? const Color(0xFF596273)
            : const Color(0xFFD4DCE5);
        final searchFillColor = Color.lerp(
          Colors.white,
          paletteColor,
          paletteColor.computeLuminance() > 0.45 ? 0.22 : 0.48,
        )!;
        final members = <Map<String, dynamic>>[
          {
            'user_id': chat.username.value,
            'nickname': chat.nickname.value,
            'avatar_url': chat.profile.value['avatar_url'],
          },
          ...chat.publicGroupMembers.value,
        ];
        final query = _desktopGroupMemberQuery.value.trim().toLowerCase();
        final filtered = members.where((member) {
          final id = (member['user_id'] ?? '').toString().toLowerCase();
          final name = (member['nickname'] ?? '').toString().toLowerCase();
          return query.isEmpty || id.contains(query) || name.contains(query);
        }).toList();
        final visible = query.isNotEmpty || _desktopGroupMembersExpanded.value
            ? filtered
            : filtered.take(12).toList();
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              style: TextStyle(color: panelTextColor, fontSize: 13),
              cursorColor: panelTextColor,
              decoration: InputDecoration(
                hintText: '搜索群成员',
                hintStyle: TextStyle(color: panelSecondaryTextColor),
                prefixIcon: Icon(
                  Icons.search,
                  size: 20,
                  color: panelSecondaryTextColor,
                ),
                isDense: true,
                filled: true,
                fillColor: searchFillColor,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(
                    color: panelSecondaryTextColor.withValues(alpha: 0.35),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(
                    color: panelSecondaryTextColor.withValues(alpha: 0.35),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: panelTextColor, width: 1.2),
                ),
              ),
              onChanged: (value) => _desktopGroupMemberQuery.value = value,
            ),
            const SizedBox(height: 16),
            Text(
              '当前在线 ${members.length} 人',
              style: TextStyle(fontSize: 12, color: panelSecondaryTextColor),
            ),
            const SizedBox(height: 12),
            if (chat.publicGroupMembersLoading.value && members.length == 1)
              const Center(child: CircularProgressIndicator())
            else if (visible.isEmpty)
              Center(
                child: Text(
                  '未找到成员',
                  style: TextStyle(color: panelSecondaryTextColor),
                ),
              )
            else
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: visible.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4,
                  childAspectRatio: 0.72,
                  crossAxisSpacing: 4,
                  mainAxisSpacing: 8,
                ),
                itemBuilder: (_, index) {
                  final member = visible[index];
                  final id = (member['user_id'] ?? '').toString();
                  final name = (member['nickname'] ?? id).toString();
                  return Tooltip(
                    message: id,
                    child: Column(
                      children: [
                        Stack(
                          children: [
                            CircleAvatar(
                              radius: 21,
                              backgroundColor: const Color(0xFFE7F3EA),
                              backgroundImage:
                                  (member['avatar_url']
                                          ?.toString()
                                          .isNotEmpty ??
                                      false)
                                  ? NetworkImage(
                                      Uri.parse(httpBase)
                                          .resolve(
                                            member['avatar_url'].toString(),
                                          )
                                          .toString(),
                                      headers: {
                                        'Authorization':
                                            'Bearer ${chat.token.value}',
                                      },
                                    )
                                  : null,
                              child:
                                  (member['avatar_url']
                                          ?.toString()
                                          .isNotEmpty ??
                                      false)
                                  ? null
                                  : Text(
                                      name.isEmpty
                                          ? '?'
                                          : name.characters.first,
                                    ),
                            ),
                            const Positioned(
                              right: 0,
                              bottom: 0,
                              child: CircleAvatar(
                                radius: 4,
                                backgroundColor: Color(0xFF07C160),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: panelTextColor,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            if (query.isEmpty && filtered.length > 12)
              TextButton(
                onPressed: () => _desktopGroupMembersExpanded.value =
                    !_desktopGroupMembersExpanded.value,
                child: Text(
                  _desktopGroupMembersExpanded.value ? '收起' : '查看更多',
                  style: TextStyle(color: panelTextColor),
                ),
              ),
            const Divider(height: 32),
            Text(
              '群聊名称',
              style: TextStyle(fontSize: 14, color: panelTextColor),
            ),
            const SizedBox(height: 8),
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                chat.publicGroupName.value,
                style: TextStyle(color: panelTextColor),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _editPublicGroupField(false),
            ),
            const Divider(height: 32),
            Text(
              '群公告',
              style: TextStyle(fontSize: 14, color: panelTextColor),
            ),
            const SizedBox(height: 8),
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                chat.publicGroupAnnouncement.value.isEmpty
                    ? '暂无群公告'
                    : chat.publicGroupAnnouncement.value,
                style: TextStyle(color: panelTextColor),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _editPublicGroupField(true),
            ),
          ],
        );
      }),
    );
  }

  Future<void> _editPublicGroupField(bool announcement) async {
    final controller = TextEditingController(
      text: announcement
          ? chat.publicGroupAnnouncement.value
          : chat.publicGroupName.value,
    );
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(announcement ? '修改群公告' : '修改群名称'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: announcement ? 6 : 1,
          maxLength: announcement ? 1000 : 64,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              final value = controller.text.trim();
              if (announcement || value.isNotEmpty)
                Navigator.pop(dialogContext, value);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null) return;
    chat.updatePublicGroupInfo(
      announcement ? chat.publicGroupName.value : result,
      announcement ? result : chat.publicGroupAnnouncement.value,
    );
  }

  void _showPublicGroupMembers() {
    chat.requestPublicGroupMembers();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('公共群聊 · 群成员'),
        content: SizedBox(
          width: 360,
          height: 420,
          child: Obx(() {
            final members = chat.publicGroupMembers;
            if (chat.publicGroupMembersLoading.value && members.isEmpty) {
              return const Center(child: CircularProgressIndicator());
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前在线 ${members.length + 1} 人',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                ListTile(
                  leading: const CircleAvatar(child: Icon(Icons.person)),
                  title: Text(chat.nickname.value),
                  subtitle: Text('${chat.username.value} · 我'),
                ),
                Expanded(
                  child: GridView.builder(
                    itemCount: members.length + 1,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 4,
                          childAspectRatio: 0.9,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                    itemBuilder: (_, index) {
                      final member = index == 0
                          ? <String, dynamic>{
                              'nickname': chat.nickname.value,
                              'user_id': chat.username.value,
                            }
                          : members[index - 1];
                      final id = (member['user_id'] ?? '').toString();
                      final nickname = (member['nickname'] ?? id).toString();
                      return Tooltip(
                        message: id,
                        child: Column(
                          children: [
                            Stack(
                              children: [
                                CircleAvatar(
                                  radius: 25,
                                  backgroundColor: const Color(0xFFE7F3EA),
                                  child: Text(
                                    nickname.isEmpty
                                        ? '?'
                                        : nickname.substring(0, 1),
                                    style: const TextStyle(fontSize: 20),
                                  ),
                                ),
                                const Positioned(
                                  right: 0,
                                  bottom: 0,
                                  child: CircleAvatar(
                                    radius: 5,
                                    backgroundColor: Color(0xFF07C160),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Text(
                              nickname,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          }),
        ),
        actions: [
          TextButton.icon(
            onPressed: chat.requestPublicGroupMembers,
            icon: const Icon(Icons.refresh),
            label: const Text('刷新'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  /// 微信的移除权限：群主可移除除自己外的任何人；管理员只能移除普通成员。
  bool _canRemoveGroupMember(String myRole, String targetRole, bool isSelf) {
    if (isSelf) return false;
    if (myRole == 'owner') return targetRole != 'owner';
    if (myRole == 'admin') return targetRole == 'member';
    return false;
  }

  /// 微信式的“减号”头像：管理模式下在头像右上角挂一个红色「－」，
  /// 点击即进入移除确认，非管理模式时就是普通头像。
  Widget _groupMemberAvatarWithRemove({
    required String name,
    String? avatarUrl,
    double radius = 21,
    required bool showRemove,
    required VoidCallback onRemove,
  }) {
    final avatar = _mobileAvatar(name, avatarUrl: avatarUrl, radius: radius);
    if (!showRemove) return avatar;
    final badge = radius * 0.85;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        avatar,
        Positioned(
          top: -badge * 0.25,
          right: -badge * 0.25,
          child: Tooltip(
            message: '移除群成员',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onRemove,
              child: Container(
                width: badge,
                height: badge,
                decoration: BoxDecoration(
                  color: const Color(0xFFE5484D),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Theme.of(context).colorScheme.surface,
                    width: 1.4,
                  ),
                ),
                child: Icon(
                  Icons.remove,
                  size: badge * 0.72,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _confirmKickGroupMember(
    String groupId,
    String userId,
    String displayName,
  ) {
    // 弹窗底色可能和页面不同，文字色按这块底色自己算，避免白字压浅底
    final background = DesktopWindowTheme.isWindowsDesktop
        ? DesktopWindowTheme.conversationContentColor
        : Theme.of(context).colorScheme.surface;
    final dark =
        ThemeData.estimateBrightnessForColor(background) == Brightness.dark;
    final onBackground = dark
        ? const Color(0xFFEDEDED)
        : const Color(0xFF191919);
    final onBackgroundSecondary = dark
        ? const Color(0xFF9A9A9A)
        : const Color(0xFF7F7F7F);

    LayerX.custom<void>(
      Builder(
        builder: (dialogContext) => Material(
          color: background,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '移除群成员',
                  style: TextStyle(
                    fontFamilyFallback: _weChatFontFallback,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: onBackground,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '确定将“$displayName”移出群聊吗？',
                  style: TextStyle(
                    fontFamilyFallback: _weChatFontFallback,
                    fontSize: 14,
                    height: 1.5,
                    color: onBackground,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '移除后对方将不能继续查看此群消息。',
                  style: TextStyle(
                    fontFamilyFallback: _weChatFontFallback,
                    fontSize: 12,
                    height: 1.5,
                    color: onBackgroundSecondary,
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    const Spacer(),
                    TextButton(
                      onPressed: () => LayerX.dismiss<void>(dialogContext),
                      child: Text(
                        '取消',
                        style: TextStyle(
                          fontFamilyFallback: _weChatFontFallback,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: onBackgroundSecondary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFE5484D),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                      ),
                      onPressed: () {
                        chat.kickGroupMember(groupId, userId);
                        LayerX.dismiss<void>(dialogContext);
                        // 等服务端处理完再拉一次成员列表，
                        // 避免被移除的人还挂在列表里
                        Future<void>.delayed(
                          const Duration(milliseconds: 400),
                          () => chat.requestGroupMembers(groupId),
                        );
                      },
                      child: Text(
                        '移除',
                        style: TextStyle(
                          fontFamilyFallback: _weChatFontFallback,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _mobileGroupMembersSheet(
    String groupId,
    BuildContext sheetContext,
  ) {
    return SafeArea(
      child: Container(
        height: MediaQuery.sizeOf(sheetContext).height * 0.82,
        decoration: BoxDecoration(
          color: Theme.of(sheetContext).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          children: [
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Theme.of(sheetContext).colorScheme.outlineVariant,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(height: 16),
            Obx(() {
              final group = chat.privateGroups.firstWhere(
                (item) => item['group_id'] == groupId,
                orElse: () => <String, dynamic>{},
              );
              final myMembers = chat.groupMemberRows
                  .where((member) => member['user_id'] == chat.username.value)
                  .toList();
              final myRole = myMembers.isEmpty
                  ? 'member'
                  : (myMembers.first['role'] ?? 'member').toString();
              final canManage = myRole == 'owner' || myRole == 'admin';
              return Row(
                children: [
                  Expanded(
                    child: Text(
                      '群聊成员（${chat.groupMemberRows.length}）',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '邀请成员',
                    onPressed: () => _showInviteToGroupDialog(groupId),
                    icon: const Icon(Icons.person_add_alt_1),
                  ),
                  if (canManage)
                    IconButton(
                      tooltip: '修改群名称',
                      onPressed: () => _showRenameGroupDialog(
                        groupId,
                        (group['name'] ?? '').toString(),
                      ),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                  if (canManage)
                    IconButton(
                      tooltip: _groupMembersManage.value ? '完成' : '管理成员',
                      onPressed: () => _groupMembersManage.value =
                          !_groupMembersManage.value,
                      icon: Icon(
                        _groupMembersManage.value
                            ? Icons.check
                            : Icons.remove_circle_outline,
                      ),
                    ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              );
            }),
            const Divider(height: 1),
            Expanded(
              child: Obx(() {
                if (chat.groupMembersGroupId.value != groupId) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (chat.groupMemberRows.isEmpty) {
                  return const Center(child: Text('暂无成员信息'));
                }
                final myMembers = chat.groupMemberRows
                    .where((member) => member['user_id'] == chat.username.value)
                    .toList();
                final myRole = myMembers.isEmpty
                    ? 'member'
                    : (myMembers.first['role'] ?? 'member').toString();
                final isOwner = myRole == 'owner';
                final canManage = isOwner || myRole == 'admin';
                return ListView.separated(
                  itemCount: chat.groupMemberRows.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final member = chat.groupMemberRows[index];
                    final id = (member['user_id'] ?? '').toString();
                    final name = (member['nickname'] ?? id).toString();
                    final role = (member['role'] ?? 'member').toString();
                    final isSelf = id == chat.username.value;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: _groupMemberAvatarWithRemove(
                        name: name,
                        avatarUrl: member['avatar_url']?.toString(),
                        radius: 21,
                        showRemove: _groupMembersManage.value &&
                            _canRemoveGroupMember(myRole, role, isSelf),
                        onRemove: () =>
                            _confirmKickGroupMember(groupId, id, name),
                      ),
                      title: Text(name),
                      subtitle: Text(
                        role == 'owner'
                            ? '群主'
                            : role == 'admin'
                                ? '管理员'
                                : '群成员',
                      ),
                      onTap: _groupMembersManage.value &&
                              _canRemoveGroupMember(myRole, role, isSelf)
                          ? () => _confirmKickGroupMember(groupId, id, name)
                          : null,
                      trailing: isSelf || !canManage
                          ? null
                          : PopupMenuButton<String>(
                              onSelected: (action) {
                                if (action == 'kick') {
                                  _confirmKickGroupMember(groupId, id, name);
                                } else if (action == 'admin' ||
                                    action == 'member') {
                                  chat.setGroupRole(groupId, id, action);
                                }
                              },
                              itemBuilder: (_) => [
                                if (isOwner && role != 'owner') ...[
                                  const PopupMenuItem(
                                    value: 'admin',
                                    child: Text('设为管理员'),
                                  ),
                                  const PopupMenuItem(
                                    value: 'member',
                                    child: Text('设为普通成员'),
                                  ),
                                  const PopupMenuItem(
                                    value: 'kick',
                                    child: Text('移出群聊'),
                                  ),
                                ],
                                if (myRole == 'admin' && role == 'member')
                                  const PopupMenuItem(
                                    value: 'kick',
                                    child: Text('移出群聊'),
                                  ),
                              ],
                            ),
                    );
                  },
                );
              }),
            ),
          ],
        ),
      ),
    );
  }

  void _showGroupMembersDialog(String groupId) {
    _groupMembersManage.value = false;
    chat.requestGroupMembers(groupId);
    if (!_isWide) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) =>
            _mobileGroupMembersSheet(groupId, sheetContext),
      );
      return;
    }
    LayerX.custom<void>(
      Builder(
        builder: (dialogContext) => Material(
          color: DesktopWindowTheme.isWindowsDesktop
              ? DesktopWindowTheme.conversationContentColor
              : Theme.of(context).dialogBackgroundColor,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Obx(() {
                    final group = chat.privateGroups.firstWhere(
                      (item) => item['group_id'] == groupId,
                      orElse: () => <String, dynamic>{},
                    );
                    final isOwner =
                        group['owner_id'] == chat.username.value;
                    final isAdmin = chat.groupMemberRows.value.any(
                      (member) =>
                          member['user_id'] == chat.username.value &&
                          member['role'] == 'admin',
                    );
                    return Row(
                      children: [
                        const Expanded(
                          child: Text(
                            '群成员与权限',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => _showInviteToGroupDialog(groupId),
                          icon: const Icon(Icons.person_add_alt_1, size: 17),
                          label: const Text('邀请成员'),
                        ),
                        if (isOwner || isAdmin)
                          TextButton.icon(
                            onPressed: () => _showRenameGroupDialog(
                              groupId,
                              (group['name'] ?? '').toString(),
                            ),
                            icon: const Icon(Icons.edit_outlined, size: 17),
                            label: const Text('修改群名'),
                          ),
                        if (isOwner || isAdmin)
                          TextButton.icon(
                            onPressed: () => _groupMembersManage.value =
                                !_groupMembersManage.value,
                            icon: Icon(
                              _groupMembersManage.value
                                  ? Icons.check
                                  : Icons.remove_circle_outline,
                              size: 17,
                            ),
                            label: Text(
                              _groupMembersManage.value ? '完成' : '管理成员',
                            ),
                          ),
                      ],
                    );
                  }),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: 420,
                    child: Obx(() {
                      final myMembers = chat.groupMemberRows
                          .where((member) =>
                              member['user_id'] == chat.username.value)
                          .toList();
                      final myRole = myMembers.isEmpty
                          ? 'member'
                          : (myMembers.first['role'] ?? 'member').toString();
                      final isOwner = myRole == 'owner';
                      final canManage = isOwner || myRole == 'admin';
                      if (chat.groupMembersGroupId.value != groupId) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (chat.groupMemberRows.isEmpty) {
                        return const Text('暂无成员信息或无权查看');
                      }
                      return ListView(
                        shrinkWrap: true,
                        children: chat.groupMemberRows.map((member) {
                          final id = member['user_id'].toString();
                          final name = (member['nickname'] ?? id).toString();
                          final role = (member['role'] ?? 'member').toString();
                          final isSelf = id == chat.username.value;
                          return ListTile(
                            dense: true,
                            leading: _groupMemberAvatarWithRemove(
                              name: name,
                              avatarUrl: member['avatar_url']?.toString(),
                              radius: 18,
                              showRemove: _groupMembersManage.value &&
                                  _canRemoveGroupMember(myRole, role, isSelf),
                              onRemove: () => _confirmKickGroupMember(
                                groupId,
                                id,
                                name,
                              ),
                            ),
                            title: Text(name),
                            subtitle: Text('$id · $role'),
                            onTap: _groupMembersManage.value &&
                                    _canRemoveGroupMember(myRole, role, isSelf)
                                ? () => _confirmKickGroupMember(
                                      groupId,
                                      id,
                                      name,
                                    )
                                : null,
                            trailing: isSelf || !canManage
                                ? null
                                : PopupMenuButton<String>(
                                    onSelected: (action) {
                                      if (action == 'admin' ||
                                          action == 'member') {
                                        chat.setGroupRole(groupId, id, action);
                                      } else if (action == 'kick') {
                                        _confirmKickGroupMember(
                                          groupId,
                                          id,
                                          name,
                                        );
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      if (isOwner && role != 'owner') ...[
                                        const PopupMenuItem(
                                          value: 'admin',
                                          child: Text('设为管理员'),
                                        ),
                                        const PopupMenuItem(
                                          value: 'member',
                                          child: Text('设为普通成员'),
                                        ),
                                        const PopupMenuItem(
                                          value: 'kick',
                                          child: Text('移出群组'),
                                        ),
                                      ],
                                      if (myRole == 'admin' && role == 'member')
                                        const PopupMenuItem(
                                          value: 'kick',
                                          child: Text('移出群组'),
                                        ),
                                    ],
                                  ),
                          );
                        }).toList(),
                      );
                    }),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => LayerX.dismiss<void>(dialogContext),
                        child: const Text('关闭'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showInviteToGroupDialog(String groupId) {
    final query = TextEditingController();
    final selected = <String>{};
    LayerX.custom<void>(
      Builder(
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final q = query.text.trim().toLowerCase();
            final friends = chat.friends.where((friend) {
              final id = (friend['user_id'] ?? '').toString();
              final name = (friend['nickname'] ?? id).toString();
              return q.isEmpty ||
                  id.toLowerCase().contains(q) ||
                  name.toLowerCase().contains(q);
            }).toList();
            return AlertDialog(
              backgroundColor: DesktopWindowTheme.isWindowsDesktop
                  ? DesktopWindowTheme.conversationContentColor
                  : Theme.of(context).dialogBackgroundColor,
              title: const Text('从通讯录邀请好友'),
              content: SizedBox(
                width: 420,
                height: 420,
                child: Column(
                  children: [
                    TextField(
                      controller: query,
                      decoration: const InputDecoration(hintText: '搜索好友'),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    Expanded(
                      child: ListView(
                        children: [
                          if (friends.isEmpty)
                            const ListTile(title: Text('没有匹配的好友')),
                          ...friends.map((friend) {
                            final id = (friend['user_id'] ?? '').toString();
                            return CheckboxListTile(
                              value: selected.contains(id),
                              title: Text(
                                (friend['nickname'] ?? id).toString(),
                              ),
                              subtitle: Text(id),
                              onChanged: (checked) => setDialogState(() {
                                if (checked == true) {
                                  selected.add(id);
                                } else {
                                  selected.remove(id);
                                }
                              }),
                            );
                          }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => LayerX.dismiss<void>(dialogContext),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: selected.isEmpty
                      ? null
                      : () {
                          for (final id in selected) {
                            chat.inviteToGroup(groupId, id);
                          }
                          LayerX.dismiss<void>(dialogContext);
                        },
                  child: Text('邀请（${selected.length}）'),
                ),
              ],
            );
          },
        ),
      ),
    ).whenComplete(query.dispose);
  }

  /// 右侧聊天对象：选中用淡绿底（不再用深绿色块），悬停给一档更浅的底色
  Widget _chatTargetTile({
    required BuildContext context,
    required bool selected,
    required String title,
    required Widget subtitleWidget,
    required Widget leading,
    required int unreadCount,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    // 选中：淡绿；悬停：极浅灰；选中后再悬停：淡绿压深一点点
    const selectedColor = Color(0xFFE8F6EE);
    const selectedHoverColor = Color(0xFFDCF0E5);
    const hoverColor = Color(0xFFF1F2F4);

    return Material(
      color: selected ? selectedColor : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        hoverColor: selected ? selectedHoverColor : hoverColor,
        splashColor: selected ? selectedHoverColor : hoverColor,
        child: Container(
          decoration: const BoxDecoration(
            border: Border(
              left: BorderSide(color: Colors.transparent, width: 0),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                leading,
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF202124),
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      DefaultTextStyle.merge(
                        style: const TextStyle(
                          color: Color(0xFF68717D),
                          fontSize: 12,
                        ),
                        child: subtitleWidget,
                      ),
                    ],
                  ),
                ),
                if (unreadCount > 0 && !selected)
                  Container(
                    margin: const EdgeInsets.only(right: 4),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF07C160),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      unreadCount > 99 ? '99+' : '$unreadCount',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ?trailing,
                if (selected && trailing == null)
                  const Icon(
                    Icons.check_circle,
                    color: Color(0xFF07C160),
                    size: 20,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================
// 消息内容：文本 / 图片 / 视频
// ============================================================

class MessageContent extends StatelessWidget {
  final ChatMessage item;
  final String token;
  const MessageContent({super.key, required this.item, required this.token});

  @override
  Widget build(BuildContext context) {
    switch (item.kind) {
      case MsgKind.image:
        return ImageBubble(url: item.mediaUrl, token: token);
      case MsgKind.video:
        return VideoBubble(url: item.mediaUrl, token: token);
      case MsgKind.file:
        return FileBubble(
          url: item.mediaUrl,
          name: item.fileName,
          size: item.fileSize,
          token: token,
        );
      case MsgKind.voice:
        return VoiceBubble(
          url: item.mediaUrl,
          seconds: item.voiceSeconds,
          token: token,
        );
      case MsgKind.text:
        return Text(item.message);
    }
  }
}

class ImageBubble extends StatelessWidget {
  final String url;
  final String token;
  const ImageBubble({super.key, required this.url, required this.token});

  Widget _error() => const SizedBox(
    width: 200,
    height: 120,
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, size: 32),
          SizedBox(height: 4),
          Text('图片加载失败', style: TextStyle(fontSize: 12)),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 700;

    return GestureDetector(
      onTap: () {
        showGeneralDialog<void>(
          context: context,
          barrierDismissible: true,
          barrierLabel: '关闭图片预览',
          barrierColor: Colors.black,
          pageBuilder: (dialogContext, animation, secondaryAnimation) {
            return ColoredBox(
              color: Colors.black,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: InteractiveViewer(
                      minScale: 0.5,
                      maxScale: 5,
                      child: Center(
                        child: Image.network(
                          url,
                          headers: {'Authorization': 'Bearer $token'},
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => _error(),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: SafeArea(
                      child: IconButton(
                        color: Colors.white,
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          Navigator.of(
                            dialogContext,
                            rootNavigator: true,
                          ).pop();
                        },
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: isWide ? 260 : 220,
            maxHeight: isWide ? 300 : 240,
          ),
          child: Image.network(
            url,
            headers: {'Authorization': 'Bearer $token'},
            fit: BoxFit.contain,
            loadingBuilder: (context, child, progress) {
              if (progress == null) return child;
              final total = progress.expectedTotalBytes;
              return SizedBox(
                width: 200,
                height: 120,
                child: Center(
                  child: CircularProgressIndicator(
                    value: total == null
                        ? null
                        : progress.cumulativeBytesLoaded / total,
                  ),
                ),
              );
            },
            errorBuilder: (_, _, _) => _error(),
          ),
        ),
      ),
    );
  }
}

class VideoBubble extends StatelessWidget {
  final String url;
  final String token;
  const VideoBubble({super.key, required this.url, required this.token});

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 700;

    return GestureDetector(
      onTap: () {
        LayerX.custom<void>(
          Builder(
            builder: (_) => VideoPlayerDialog(url: url, token: token),
          ),
        );
      },
      child: Container(
        width: isWide ? 240 : 200,
        height: isWide ? 150 : 120,
        decoration: BoxDecoration(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.play_circle_fill, size: 52, color: Colors.white),
            SizedBox(height: 6),
            Text(
              '视频，点击播放',
              style: TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class VideoPlayerDialog extends StatefulWidget {
  final String url;
  final String token;
  const VideoPlayerDialog({super.key, required this.url, required this.token});

  @override
  State<VideoPlayerDialog> createState() => _VideoPlayerDialogState();
}

class _VideoPlayerDialogState extends State<VideoPlayerDialog> {
  late final Player _player = Player();
  late final VideoController _controller = VideoController(_player);
  final _error = RxState<String?>(null);
  StreamSubscription? _errorSub;

  @override
  void initState() {
    super.initState();
    _errorSub = _player.stream.error.listen((e) {
      _error.value = '播放失败：$e';
    });
    _player.open(
      Media(
        widget.url,
        httpHeaders: {'Authorization': 'Bearer ${widget.token}'},
      ),
    );
  }

  @override
  void dispose() {
    _errorSub?.cancel();
    _player.dispose();
    _error.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: Obx(
              () => _error.value != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          _error.value!,
                          style: const TextStyle(color: Colors.white),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : Video(controller: _controller),
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: SafeArea(
              child: IconButton(
                color: Colors.white,
                icon: const Icon(Icons.close),
                onPressed: () => LayerX.dismiss<void>(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// 文件消息：先尝试调用系统应用打开，失败后提供跨平台另存
// ============================================================

class FileBubble extends StatelessWidget {
  final String url;
  final String name;
  final int size;
  final String token;
  const FileBubble({
    super.key,
    required this.url,
    required this.name,
    required this.size,
    required this.token,
  });

  void _showMessage(BuildContext context, String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _downloadAndOpen(BuildContext context) async {
    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(url))
        ..headers['Authorization'] = 'Bearer $token';
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }

      // 浏览器没有本地文件路径可交给系统打开，直接走浏览器下载。
      if (kIsWeb) {
        final saved = await FilePicker.saveFileFromStream(
          fileName: name,
          data: response.stream.map((chunk) => Uint8List.fromList(chunk)),
          dialogTitle: '保存附件',
        );
        if (saved != null) _showMessage(context, '文件已保存');
        return;
      }

      // 原生端先流式写入应用临时目录，避免把整个大文件一次性读入内存。
      final tempPath = await writeDownloadedFile(response.stream, name);
      var opened = false;
      try {
        final result = await OpenFilex.open(tempPath);
        opened = result.type == ResultType.done;
      } catch (_) {
        opened = false;
      }

      if (opened) {
        _showMessage(context, '已调用系统应用打开文件');
        return;
      }

      // 没有可用的默认应用时，调用系统另存为界面。
      final saved = await FilePicker.saveFileFromStream(
        fileName: name,
        data: readDownloadedFile(tempPath),
        dialogTitle: '另存文件',
      );
      if (saved != null) {
        _showMessage(context, '文件已另存');
      } else {
        _showMessage(context, '没有可打开此文件的应用，可再次点击尝试另存');
      }
    } catch (error) {
      debugPrint('文件下载或打开失败：$error');
      _showMessage(context, '文件处理失败：$error');
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => _downloadAndOpen(context),
      child: SizedBox(
        width: 240,
        child: Row(
          children: [
            const Icon(Icons.insert_drive_file_outlined, size: 40),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(
                    size > 0 ? '${fmtSize(size)} · 点击打开' : '点击打开',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// 语音消息：点击播放 / 再点停止，同一时间只播放一条
// ============================================================

class VoiceBubble extends StatefulWidget {
  final String url;
  final int seconds;
  final String token;
  const VoiceBubble({
    super.key,
    required this.url,
    required this.seconds,
    required this.token,
  });

  @override
  State<VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<VoiceBubble> {
  static _VoiceBubbleState? _current;

  Player? _player;
  StreamSubscription? _sub;
  final _playing = false.rx;

  Future<void> _stop() async {
    await _player?.stop();
    _playing.value = false;
  }

  Future<void> _toggle() async {
    if (_playing.value) {
      await _stop();
      return;
    }
    if (_current != null && _current != this) {
      await _current!._stop();
    }
    final player = _player ??= Player();
    _sub ??= player.stream.completed.listen((done) {
      if (done) _playing.value = false;
    });
    _current = this;
    await player.open(
      Media(
        widget.url,
        httpHeaders: {'Authorization': 'Bearer ${widget.token}'},
      ),
    );
    _playing.value = true;
  }

  @override
  void dispose() {
    if (_current == this) _current = null;
    _sub?.cancel();
    _player?.dispose();
    _playing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = (90 + widget.seconds * 3).clamp(90, 220).toDouble();
    return InkWell(
      onTap: _toggle,
      child: SizedBox(
        width: width,
        child: Row(
          children: [
            Obx(
              () => Icon(
                _playing.value
                    ? Icons.stop_circle_outlined
                    : Icons.play_circle_outline,
                size: 28,
              ),
            ),
            const SizedBox(width: 8),
            Text('${widget.seconds}″'),
          ],
        ),
      ),
    );
  }
}
//（注：内容由AI生成）

/// 微信桌面端通讯录的行：整行可点。
/// 悬停时卡片轻轻抬起（浅阴影），选中时抬得更高、阴影更实，
/// 一眼能看出「鼠标停在哪一行」和「当前选的是哪一行」。
class _DesktopContactRow extends StatefulWidget {
  const _DesktopContactRow({
    required this.leading,
    required this.title,
    this.subtitle,
    this.trailing,
    this.selected = false,
    this.onTap,
  });

  final Widget leading;
  final Widget title;
  final Widget? subtitle;
  final Widget? trailing;
  final bool selected;
  final VoidCallback? onTap;

  @override
  State<_DesktopContactRow> createState() => _DesktopContactRowState();
}

class _DesktopContactRowState extends State<_DesktopContactRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    const radius = BorderRadius.all(Radius.circular(8));
    // 行内容本身就是深色字，卡片统一用浅底保证可读性；
    // 选中的卡片带一点极淡的绿，微信的选中色系，但不用实心绿块。
    final cardColor = widget.selected
        ? const Color(0xFFE8F6EE)
        : Colors.white;
    final raised = _hovered || widget.selected;

    final shadows = <BoxShadow>[
      if (raised)
        BoxShadow(
          color: Colors.black.withValues(
            alpha: dark ? 0.55 : (widget.selected ? 0.22 : 0.12),
          ),
          blurRadius: widget.selected ? 22 : 14,
          spreadRadius: widget.selected ? 0.5 : 0,
          offset: Offset(0, widget.selected ? 6 : 4),
        ),
      if (raised)
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.30 : 0.06),
          blurRadius: 3,
          offset: const Offset(0, 1),
        ),
    ];

    return MouseRegion(
      onEnter: (_) {
        if (mounted) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (mounted) setState(() => _hovered = false);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: raised ? cardColor : Colors.transparent,
          borderRadius: radius,
          boxShadow: shadows.isEmpty ? null : shadows,
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Colors.black.withValues(alpha: dark ? 0.10 : 0.04),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                children: [
                  widget.leading,
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        widget.title,
                        if (widget.subtitle != null) ...[
                          const SizedBox(height: 3),
                          widget.subtitle!,
                        ],
                      ],
                    ),
                  ),
                  if (widget.trailing != null) ...[
                    const SizedBox(width: 10),
                    widget.trailing!,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 分组标题（我的好友 / 新的朋友之上的小标题）。
/// 它是标题不是列表项：不接受悬停变色、不出阴影、不闪水波纹，
/// 但保留点击——点它仍然把通讯录切回「好友」分组。
class _DesktopSectionHeader extends StatelessWidget {
  const _DesktopSectionHeader({required this.text, this.onTap});

  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 2),
      child: Material(
        color: Colors.transparent,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          hoverColor: Colors.transparent,
          highlightColor: Colors.transparent,
          splashColor: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
            child: Text(
              text,
              style: const TextStyle(fontSize: 12, color: Color(0xFF999999)),
            ),
          ),
        ),
      ),
    );
  }
}
//（注：内容由AI生成）
