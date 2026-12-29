class Contact {
  final String pid;
  final String name;
  final String? avatarUrl;
  final String? bio;
  final String? gender;
  final String? region;
  final DateTime? createdAt;
  final DateTime? lastSeenAt;

  Contact({
    required this.pid,
    required this.name,
    this.avatarUrl,
    this.bio,
    this.gender,
    this.region,
    this.createdAt,
    this.lastSeenAt,
  });

  factory Contact.fromJson(Map<String, dynamic> json) {
    return Contact(
      pid: json['pid'] as String? ?? '',
      name: json['name'] as String? ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      bio: json['bio'] as String?,
      gender: json['gender'] as String?,
      region: json['region'] as String?,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
      lastSeenAt: DateTime.tryParse(json['lastSeenAt'] as String? ?? ''),
    );
  }
}

class UserProfile {
  final String pid;
  final String name;
  final String? avatarUrl;
  final String? bio;
  final String? gender;
  final String? region;
  final DateTime? createdAt;
  final DateTime? lastSeenAt;
  final String chatId;
  final String? accountHint;
  final bool self;

  UserProfile({
    required this.pid,
    required this.name,
    this.avatarUrl,
    this.bio,
    this.gender,
    this.region,
    this.createdAt,
    this.lastSeenAt,
    this.chatId = '',
    this.accountHint,
    this.self = false,
  });

  String get displayChatId {
    if (chatId.isNotEmpty) return chatId;
    final clean = pid.replaceAll('-', '').toUpperCase();
    if (clean.isEmpty) return '';
    return 'WH-${clean.length > 8 ? clean.substring(0, 8) : clean}';
  }

  String get genderLabel {
    switch (gender) {
      case 'male':
        return '男';
      case 'female':
        return '女';
      case 'other':
        return '其他';
      default:
        return '';
    }
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      pid: json['pid'] as String? ?? '',
      name: (json['name'] ?? json['nickname']) as String? ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      bio: json['bio'] as String?,
      gender: json['gender'] as String?,
      region: json['region'] as String?,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
      lastSeenAt: DateTime.tryParse(json['lastSeenAt'] as String? ?? ''),
      chatId: json['chatId'] as String? ?? '',
      accountHint: json['accountHint'] as String?,
      self: json['self'] == true,
    );
  }
}

class Member {
  final String pid;
  final String name;
  final String? avatarUrl;
  final String role;

  Member({required this.pid, required this.name, this.avatarUrl, required this.role});

  factory Member.fromJson(Map<String, dynamic> json) {
    return Member(
      pid: json['pid'] as String? ?? '',
      name: json['name'] as String? ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      role: json['role'] as String? ?? 'member',
    );
  }
}

class Conversation {
  final int id;
  final String type;
  final String? name;
  final String displayName;
  final String? avatarUrl;
  final String? lastMessage;
  final DateTime? lastMessageAt;
  final int unread;
  final List<Member> members;

  Conversation({
    required this.id,
    required this.type,
    this.name,
    required this.displayName,
    this.avatarUrl,
    this.lastMessage,
    this.lastMessageAt,
    required this.unread,
    required this.members,
  });

  factory Conversation.fromJson(Map<String, dynamic> json) {
    return Conversation(
      id: (json['id'] as num?)?.toInt() ?? 0,
      type: json['type'] as String? ?? 'single',
      name: json['name'] as String?,
      displayName: json['displayName'] as String? ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      lastMessage: json['lastMessage'] as String?,
      lastMessageAt: DateTime.tryParse(json['lastMessageAt'] as String? ?? ''),
      unread: (json['unread'] as num?)?.toInt() ?? 0,
      members: (json['members'] as List<dynamic>? ?? [])
          .map((e) => Member.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

/// 消息本地发送状态：服务端返回的一律视为已发送。
enum MessageState { sending, sent, failed }

class ChatMessage {
  final int id;
  final int conversationId;
  final String senderPid;
  final String senderName;
  final String? senderAvatar;
  final String kind;
  final String content;
  final String? imageUrl;
  final String clientMsgId;
  final DateTime? createdAt;
  final MessageState state;

  ChatMessage({
    required this.id,
    required this.conversationId,
    required this.senderPid,
    required this.senderName,
    this.senderAvatar,
    required this.kind,
    required this.content,
    this.imageUrl,
    required this.clientMsgId,
    this.createdAt,
    this.state = MessageState.sent,
  });

  ChatMessage copyWith({
    int? id,
    String? senderName,
    String? imageUrl,
    DateTime? createdAt,
    MessageState? state,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      conversationId: conversationId,
      senderPid: senderPid,
      senderName: senderName ?? this.senderName,
      senderAvatar: senderAvatar,
      kind: kind,
      content: content,
      imageUrl: imageUrl ?? this.imageUrl,
      clientMsgId: clientMsgId,
      createdAt: createdAt ?? this.createdAt,
      state: state ?? this.state,
    );
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      id: (json['id'] as num?)?.toInt() ?? 0,
      conversationId: (json['conversationId'] as num?)?.toInt() ?? 0,
      senderPid: json['senderPid'] as String? ?? '',
      senderName: json['senderName'] as String? ?? '',
      senderAvatar: json['senderAvatar'] as String?,
      kind: json['kind'] as String? ?? 'text',
      content: json['content'] as String? ?? '',
      imageUrl: json['imageUrl'] as String?,
      clientMsgId: json['clientMsgId'] as String? ?? '',
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
    );
  }
}

class MessagePage {
  final List<ChatMessage> messages;
  final bool hasMore;

  MessagePage({required this.messages, required this.hasMore});

  factory MessagePage.fromJson(Map<String, dynamic> json) {
    return MessagePage(
      messages: (json['messages'] as List<dynamic>? ?? [])
          .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
          .toList(),
      hasMore: json['hasMore'] as bool? ?? false,
    );
  }
}

class UpdateInfo {
  final bool hasUpdate;
  final String platform;
  final String latestVersion;
  final int latestBuild;
  final bool force;
  final String releaseNotes;
  final String downloadUrl;
  final String mirrorUrl;
  final String sha256;
  final int sizeBytes;
  final String publishedAt;

  UpdateInfo({
    required this.hasUpdate,
    required this.platform,
    required this.latestVersion,
    required this.latestBuild,
    required this.force,
    required this.releaseNotes,
    required this.downloadUrl,
    required this.mirrorUrl,
    required this.sha256,
    required this.sizeBytes,
    required this.publishedAt,
  });

  factory UpdateInfo.fromJson(Map<String, dynamic> json,
      {bool defaultHasUpdate = false}) {
    return UpdateInfo(
      hasUpdate: json['hasUpdate'] as bool? ?? defaultHasUpdate,
      platform: json['platform'] as String? ?? '',
      latestVersion: json['latestVersion'] as String? ?? '',
      latestBuild: (json['latestBuild'] as num?)?.toInt() ?? 0,
      force: json['force'] as bool? ?? false,
      releaseNotes: json['releaseNotes'] as String? ?? '',
      downloadUrl: json['downloadUrl'] as String? ?? '',
      mirrorUrl: json['mirrorUrl'] as String? ?? '',
      sha256: json['sha256'] as String? ?? '',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      publishedAt: json['publishedAt'] as String? ?? '',
    );
  }

  bool isNewerThan(String currentVersion, int currentBuild) {
    if (latestBuild > 0 && currentBuild > 0) {
      return latestBuild > currentBuild;
    }
    List<int> parse(String raw) {
      final core = raw.split(RegExp(r'[-+]')).first.split('.');
      return [
        for (var i = 0; i < 3; i++)
          i < core.length ? (int.tryParse(core[i]) ?? 0) : 0,
      ];
    }

    final a = parse(latestVersion);
    final b = parse(currentVersion);
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }
}
