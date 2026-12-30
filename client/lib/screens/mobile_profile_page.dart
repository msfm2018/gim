import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rxflare/rxflare.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../controllers/chat_controller.dart';
import '../core/app_config.dart';

class MobileProfilePage extends StatefulWidget {
  const MobileProfilePage({super.key});

  @override
  State<MobileProfilePage> createState() => _MobileProfilePageState();
}

class _MobileProfilePageState extends State<MobileProfilePage> {
  late final ChatController chat;
  late final TextEditingController _nickname;
  late final TextEditingController _region;
  late final TextEditingController _phone;
  late final TextEditingController _signature;
  final _gender = '未设置'.rx;
  final _avatarUrl = ''.rx;
  final _ringtoneEnabled = true.rx;
  final _saving = false.rx;
  bool _profileLoaded = false;

  @override
  void initState() {
    super.initState();
    chat = rxr.args<ChatController>() ??
        (throw StateError('MobileProfilePage 缺少 ChatController 路由参数'));
    final p = chat.profile.value;
    _nickname = TextEditingController(text: p['nickname']?.toString() ?? chat.nickname.value);
    _region = TextEditingController(text: p['region']?.toString() ?? '');
    _phone = TextEditingController(text: p['phone']?.toString() ?? '');
    _signature = TextEditingController(text: p['signature']?.toString() ?? '');
    _gender.value = p['gender']?.toString().isNotEmpty == true ? p['gender'].toString() : '未设置';
    _avatarUrl.value = p['avatar_url']?.toString() ?? '';
    _loadRingtone();
  }

  Future<void> _loadRingtone() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) _ringtoneEnabled.value = prefs.getBool('groupim.call_ringtone_enabled') ?? true;
  }

  void _syncProfile(Map<String, dynamic> p) {
    if (_profileLoaded || p['user_id'] == null) return;
    _profileLoaded = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _nickname.text = p['nickname']?.toString() ?? _nickname.text;
      _region.text = p['region']?.toString() ?? '';
      _phone.text = p['phone']?.toString() ?? '';
      _signature.text = p['signature']?.toString() ?? '';
      _gender.value = p['gender']?.toString().isNotEmpty == true ? p['gender'].toString() : '未设置';
      _avatarUrl.value = p['avatar_url']?.toString() ?? '';
    });
  }

  Future<void> _chooseAvatar() async {
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 88,
      );
      if (file == null) return;
      final url = await chat.uploadProfileAvatar(file);
      if (mounted) _avatarUrl.value = url;
    } catch (e) {
      if (mounted) _message('头像上传失败：$e');
    }
  }

  Future<void> _save() async {
    if (_saving.value) return;
    final name = _nickname.text.trim();
    if (name.isEmpty) return _message('昵称不能为空');
    if (name.length > 32 || _region.text.length > 64 || _phone.text.length > 24 || _signature.text.length > 120) {
      return _message('资料内容超出长度限制');
    }
    _saving.value = true;
    try {
      await chat.saveProfile({
        'nickname': name,
        'avatar_url': _avatarUrl.value,
        'gender': _gender.value == '未设置' ? '' : _gender.value,
        'region': _region.text.trim(),
        'phone': _phone.text.trim(),
        'signature': _signature.text.trim(),
      });
      if (!mounted) return;
      _message('个人资料已保存');
      rxr.back<void>();
    } catch (e) {
      if (mounted) _message('保存失败：$e');
    } finally {
      if (mounted) _saving.value = false;
    }
  }

  Future<void> _setRingtone(bool value) async {
    _ringtoneEnabled.value = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('groupim.call_ringtone_enabled', value);
  }

  void _message(String value) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));

  @override
  void dispose() {
    _nickname.dispose();
    _region.dispose();
    _phone.dispose();
    _signature.dispose();
    _gender.dispose();
    _avatarUrl.dispose();
    _ringtoneEnabled.dispose();
    _saving.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('个人资料'),
        actions: [Obx(() => TextButton(
          onPressed: _saving.value ? null : _save,
          child: _saving.value ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('保存'),
        ))],
      ),
      body: Obx(() {
        _syncProfile(chat.profile.value);
        return ListView(
        padding: const EdgeInsets.only(bottom: 28),
        children: [
          const SizedBox(height: 12),
          Material(
            color: theme.colorScheme.surface,
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              title: const Text('头像'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                CircleAvatar(
                  radius: 28,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  backgroundImage: _avatarUrl.value.isEmpty ? null : NetworkImage(
                      Uri.parse(httpBase).resolve(_avatarUrl.value).toString(),
                      headers: {'Authorization': 'Bearer ${chat.token.value}'},
                    ),
                  child: _avatarUrl.value.isEmpty ? const Icon(Icons.person_outline_rounded, size: 30) : null,
                ),
                const SizedBox(width: 10),
                const Icon(Icons.chevron_right_rounded),
              ]),
              onTap: _chooseAvatar,
            ),
          ),
          const SizedBox(height: 10),
          _section(theme, '基本资料', [
            _field('昵称', _nickname, maxLength: 32),
            ListTile(
              title: const Text('性别'),
              trailing: DropdownButton<String>(
                value: _gender.value,
                underline: const SizedBox.shrink(),
                items: const ['未设置', '男', '女', '其他'].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
                onChanged: (v) => _gender.value = v ?? '未设置',
              ),
            ),
            _field('地区', _region, maxLength: 64),
            _field('手机号', _phone, maxLength: 24, keyboardType: TextInputType.phone),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Text(
                '手机号仅本人可见，不会展示给好友或群成员。',
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            _field('个性签名', _signature, maxLength: 120, maxLines: 2),
          ]),
          const SizedBox(height: 10),
          _section(theme, '通话设置', [
            SwitchListTile(
              title: const Text('来电提示音'),
              subtitle: const Text('仅保存在本机，不同步到其他设备'),
              value: _ringtoneEnabled.value,
              onChanged: _setRingtone,
            ),
          ]),
          const SizedBox(height: 10),
          _section(theme, '账号信息', [
            ListTile(title: const Text('账号'), subtitle: Text(chat.username.value)),
          ]),
        ],
      );
      }),
    );
  }

  Widget _section(ThemeData theme, String title, List<Widget> children) => Material(
    color: theme.colorScheme.surface,
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w600)),
      ),
      ...children,
    ]),
  );

  Widget _field(String label, TextEditingController controller, {int? maxLength, int maxLines = 1, TextInputType? keyboardType}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
    child: TextField(
      controller: controller,
      maxLength: maxLength,
      maxLines: maxLines,
      keyboardType: keyboardType,
      decoration: InputDecoration(labelText: label, counterText: '', isDense: true, border: const OutlineInputBorder()),
    ),
  );
}
