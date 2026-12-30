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
  final int lastReadMessageId;

  Member({
    required this.pid,
    required this.name,
    this.avatarUrl,
    required this.role,
    this.lastReadMessageId = 0,
  });

  Member copyWith({int? lastReadMessageId}) {
    return Member(
      pid: pid,
      name: name,
      avatarUrl: avatarUrl,
      role: role,
      lastReadMessageId: lastReadMessageId ?? this.lastReadMessageId,
    );
  }

  factory Member.fromJson(Map<String, dynamic> json) {
    return Member(
      pid: json['pid'] as String? ?? '',
      name: json['name'] as String? ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      role: json['role'] as String? ?? 'member',
      lastReadMessageId: (json['lastReadMessageId'] as num?)?.toInt() ?? 0,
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

class ReplyPreview {
  final int id;
  final String senderPid;
  final String senderName;
  final String kind;
  final String content;
  final bool recalled;

  const ReplyPreview({
    required this.id,
    required this.senderPid,
    required this.senderName,
    required this.kind,
    required this.content,
    this.recalled = false,
  });

  String get displayText {
    if (recalled) return '原消息已撤回';
    if (kind == 'image') return '[图片]';
    if (kind == 'file') return '[文件] $content';
    return content;
  }

  ReplyPreview copyWith({String? content, bool? recalled}) {
    return ReplyPreview(
      id: id,
      senderPid: senderPid,
      senderName: senderName,
      kind: kind,
      content: content ?? this.content,
      recalled: recalled ?? this.recalled,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'senderPid': senderPid,
        'senderName': senderName,
        'kind': kind,
        'content': content,
        'recalled': recalled,
      };

  factory ReplyPreview.fromJson(Map<String, dynamic> json) {
    return ReplyPreview(
      id: (json['id'] as num?)?.toInt() ?? 0,
      senderPid: json['senderPid'] as String? ?? '',
      senderName: json['senderName'] as String? ?? '',
      kind: json['kind'] as String? ?? 'text',
      content: json['content'] as String? ?? '',
      recalled: json['recalled'] == true,
    );
  }
}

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
  final int? replyToId;
  final ReplyPreview? replyTo;
  final bool recalled;
  final DateTime? recalledAt;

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
    this.replyToId,
    this.replyTo,
    this.recalled = false,
    this.recalledAt,
  });

  bool canRecallNow({String? myPid, DateTime? now}) {
    if (recalled || state != MessageState.sent || id <= 0) return false;
    if (myPid != null && senderPid != myPid) return false;
    final created = createdAt;
    if (created == null) return true;
    final ref = now ?? DateTime.now();
    return ref.difference(created) <= const Duration(minutes: 2);
  }

  ReplyPreview toReplyPreview() {
    final text = recalled
        ? ''
        : (kind == 'image'
            ? '[图片]'
            : (kind == 'file' ? '[文件] $content' : content));
    return ReplyPreview(
      id: id,
      senderPid: senderPid,
      senderName: senderName,
      kind: kind,
      content: text.length > 120 ? '${text.substring(0, 119)}…' : text,
      recalled: recalled,
    );
  }

  ChatMessage copyWith({
    int? id,
    String? senderName,
    String? content,
    String? imageUrl,
    bool clearImageUrl = false,
    DateTime? createdAt,
    MessageState? state,
    int? replyToId,
    ReplyPreview? replyTo,
    bool? recalled,
    DateTime? recalledAt,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      conversationId: conversationId,
      senderPid: senderPid,
      senderName: senderName ?? this.senderName,
      senderAvatar: senderAvatar,
      kind: kind,
      content: content ?? this.content,
      imageUrl: clearImageUrl ? null : (imageUrl ?? this.imageUrl),
      clientMsgId: clientMsgId,
      createdAt: createdAt ?? this.createdAt,
      state: state ?? this.state,
      replyToId: replyToId ?? this.replyToId,
      replyTo: replyTo ?? this.replyTo,
      recalled: recalled ?? this.recalled,
      recalledAt: recalledAt ?? this.recalledAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'conversationId': conversationId,
        'senderPid': senderPid,
        'senderName': senderName,
        'senderAvatar': senderAvatar,
        'kind': kind,
        'content': content,
        'imageUrl': imageUrl,
        'clientMsgId': clientMsgId,
        'createdAt': createdAt?.toIso8601String(),
        'replyToId': replyToId,
        'replyTo': replyTo?.toJson(),
        'recalled': recalled,
        'recalledAt': recalledAt?.toIso8601String(),
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawReply = json['replyTo'];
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
      replyToId: (json['replyToId'] as num?)?.toInt(),
      replyTo: rawReply is Map<String, dynamic>
          ? ReplyPreview.fromJson(rawReply)
          : null,
      recalled: json['recalled'] == true || json['recalledAt'] != null,
      recalledAt: DateTime.tryParse(json['recalledAt'] as String? ?? ''),
    );
  }
}

class MessagePage {
  final List<ChatMessage> messages;
  final bool hasMore;
  final Map<String, int> readCursors;

  MessagePage({
    required this.messages,
    required this.hasMore,
    this.readCursors = const {},
  });

  factory MessagePage.fromJson(Map<String, dynamic> json) {
    final rawCursors = json['readCursors'];
    final cursors = <String, int>{};
    if (rawCursors is Map) {
      for (final entry in rawCursors.entries) {
        final v = entry.value;
        if (v is num) cursors[entry.key.toString()] = v.toInt();
      }
    }
    return MessagePage(
      messages: (json['messages'] as List<dynamic>? ?? [])
          .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
          .toList(),
      hasMore: json['hasMore'] as bool? ?? false,
      readCursors: cursors,
    );
  }
}

class RecallEvent {
  final int conversationId;
  final int messageId;
  final String recalledByPid;
  final String recalledByName;
  final DateTime? recalledAt;
  final String? lastMessage;

  const RecallEvent({
    required this.conversationId,
    required this.messageId,
    required this.recalledByPid,
    required this.recalledByName,
    this.recalledAt,
    this.lastMessage,
  });

  factory RecallEvent.fromJson(Map<String, dynamic> json) {
    return RecallEvent(
      conversationId: (json['conversationId'] as num?)?.toInt() ?? 0,
      messageId: (json['messageId'] as num?)?.toInt() ?? 0,
      recalledByPid: json['recalledByPid'] as String? ?? '',
      recalledByName: json['recalledByName'] as String? ?? '',
      recalledAt: DateTime.tryParse(json['recalledAt'] as String? ?? ''),
      lastMessage: json['lastMessage'] as String?,
    );
  }
}

class ReadReceiptEvent {
  final int conversationId;
  final String readerPid;
  final String readerName;
  final int lastReadMessageId;

  const ReadReceiptEvent({
    required this.conversationId,
    required this.readerPid,
    required this.readerName,
    required this.lastReadMessageId,
  });

  factory ReadReceiptEvent.fromJson(Map<String, dynamic> json) {
    return ReadReceiptEvent(
      conversationId: (json['conversationId'] as num?)?.toInt() ?? 0,
      readerPid: json['readerPid'] as String? ?? '',
      readerName: json['readerName'] as String? ?? '',
      lastReadMessageId: (json['lastReadMessageId'] as num?)?.toInt() ?? 0,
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
