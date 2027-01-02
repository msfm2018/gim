import 'package:material_ui/material_ui.dart';
import 'package:rxflare/rxflare.dart';

import '../controllers/chat_controller.dart';
import '../core/app_config.dart';

class MobileContactProfileArgs {
  const MobileContactProfileArgs({
    required this.chat,
    required this.friendId,
    required this.onMessage,
  });

  final ChatController chat;
  final String friendId;
  final VoidCallback onMessage;
}

class MobileContactProfilePage extends StatelessWidget {
  const MobileContactProfilePage({super.key});

  @override
  Widget build(BuildContext context) {
    final args = rxr.args<MobileContactProfileArgs>();
    if (args == null) {
      return const Scaffold(
        body: Center(child: Text('好友资料页面缺少路由参数')),
      );
    }
    final chat = args.chat;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final id = args.friendId;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(title: const Text('好友信息')),
      body: Obx(() {
        final matches = chat.friends.where(
          (friend) => friend['user_id'].toString() == id,
        );
        if (matches.isEmpty) {
          return const Center(child: Text('该好友资料暂不可用'));
        }
        final friend = matches.first;
        final name = (friend['nickname'] ?? id).toString();
        final online = friend['online'] == true;
        final avatarUrl = friend['avatar_url']?.toString().trim() ?? '';
        return SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 36,
                    backgroundColor: scheme.surfaceContainerHighest,
                    backgroundImage: avatarUrl.isEmpty
                        ? null
                        : NetworkImage(
                              Uri.parse(httpBase).resolve(avatarUrl).toString(),
                              headers: {'Authorization': 'Bearer ${chat.token.value}'},
                            ),
                    child: avatarUrl.isNotEmpty
                        ? null
                        : Text(
                            name.isEmpty ? '?' : String.fromCharCode(name.runes.first),
                            style: TextStyle(color: scheme.onSurface, fontSize: 28),
                          ),
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name, style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 8),
                        Text('GroupIM ID：$id', style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant)),
                        const SizedBox(height: 6),
                        Text(online ? '在线' : '离线', style: TextStyle(
                          color: online ? scheme.primary : scheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 32),
              const Divider(),
              _infoRow(context, '昵称', name),
              _infoRow(context, 'GroupIM ID', id),
              _infoRow(context, '状态', online ? '在线' : '离线'),
              for (final entry in const {'gender': '性别', 'region': '地区', 'signature': '个性签名'}.entries)
                if ((friend[entry.key] ?? '').toString().isNotEmpty)
                  _infoRow(context, entry.value, friend[entry.key].toString()),
              const SizedBox(height: 32),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.primary,
                  foregroundColor: scheme.onPrimary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: () {
                  rxr.back<void>();
                  args.onMessage();
                },
                icon: const Icon(Icons.chat_bubble_outline),
                label: const Text('发信息'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: online ? () {
                  rxr.back<void>();
                  chat.startCall(id);
                } : null,
                icon: const Icon(Icons.call_outlined),
                label: const Text('语音通话'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: online ? () {
                  rxr.back<void>();
                  chat.startCall(id, video: true);
                } : null,
                icon: const Icon(Icons.videocam_outlined),
                label: const Text('视频通话'),
              ),
              const SizedBox(height: 28),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: scheme.error,
                  side: BorderSide(color: scheme.error),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: () async {
                  await chat.removeFriendAndDeleteConversation(id);
                  if (chat.status.value == '已移除联系人并删除聊天记录') {
                    rxr.back<void>();
                  }
                },
                icon: const Icon(Icons.person_remove_outlined),
                label: const Text('移除联系人并删除聊天记录'),
              ),
            ],
          ),
        );
      }),
    );
  }

  Widget _infoRow(BuildContext context, String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: Text(label, style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant)),
          ),
          Expanded(
            child: Text(value, style: TextStyle(fontSize: 14, color: scheme.onSurface)),
          ),
        ],
      ),
    );
  }
}
