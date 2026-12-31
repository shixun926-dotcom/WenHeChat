class Contact {
  final String pid;
  final String name;
  final String? avatarUrl;
  final String? bio;
  final String? gender;
  final String? region;
  final DateTime? createdAt;
  final DateTime? lastSeenAt;
  final int? groupId;
  final String? groupName;
  final int groupOrder;

  Contact({
    required this.pid,
    required this.name,
    this.avatarUrl,
    this.bio,
    this.gender,
    this.region,
    this.createdAt,
    this.lastSeenAt,
    this.groupId,
    this.groupName,
    this.groupOrder = 0x7fffffff,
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
      groupId: (json['groupId'] as num?)?.toInt(),
      groupName: json['groupName'] as String?,
      groupOrder: (json['groupOrder'] as num?)?.toInt() ?? 0x7fffffff,
    );
  }
}

class OrgGroup {
  final int id;
  final String name;
  final int sortOrder;
  final int memberCount;

  OrgGroup({
    required this.id,
    required this.name,
    required this.sortOrder,
    this.memberCount = 0,
  });

  factory OrgGroup.fromJson(Map<String, dynamic> json) {
    return OrgGroup(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: json['name'] as String? ?? '',
      sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
      memberCount: (json['memberCount'] as num?)?.toInt() ?? 0,
    );
  }
}

class AdminUser {
  final String pid;
  final String name;
  final String? avatarUrl;
  final String chatId;
  final String? accountHint;
  final int? groupId;
  final String? groupName;
  final int groupOrder;
  final bool whitelisted;
  final DateTime? createdAt;
  final DateTime? lastSeenAt;

  AdminUser({
    required this.pid,
    required this.name,
    this.avatarUrl,
    this.chatId = '',
    this.accountHint,
    this.groupId,
    this.groupName,
    this.groupOrder = 0x7fffffff,
    this.whitelisted = false,
    this.createdAt,
    this.lastSeenAt,
  });

  factory AdminUser.fromJson(Map<String, dynamic> json) {
    return AdminUser(
      pid: json['pid'] as String? ?? '',
      name: json['name'] as String? ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      chatId: json['chatId'] as String? ?? '',
      accountHint: json['accountHint'] as String?,
      groupId: (json['groupId'] as num?)?.toInt(),
      groupName: json['groupName'] as String?,
      groupOrder: (json['groupOrder'] as num?)?.toInt() ?? 0x7fffffff,
      whitelisted: json['whitelisted'] == true,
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
  final int? groupId;
  final String? groupName;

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
    this.groupId,
    this.groupName,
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
      groupId: (json['groupId'] as num?)?.toInt(),
      groupName: json['groupName'] as String?,
    );
  }
}

class Member {
  final String pid;
  final String name;
  final String? avatarUrl;
  final String role;
  final int lastReadMessageId;
  final String? groupNickname;

  Member({
    required this.pid,
    required this.name,
    this.avatarUrl,
    required this.role,
    this.lastReadMessageId = 0,
    this.groupNickname,
  });

  String get displayName =>
      (groupNickname?.trim().isNotEmpty ?? false) ? groupNickname!.trim() : name;

  Member copyWith({int? lastReadMessageId, String? groupNickname}) {
    return Member(
      pid: pid,
      name: name,
      avatarUrl: avatarUrl,
      role: role,
      lastReadMessageId: lastReadMessageId ?? this.lastReadMessageId,
      groupNickname: groupNickname ?? this.groupNickname,
    );
  }

  factory Member.fromJson(Map<String, dynamic> json) {
    return Member(
      pid: json['pid'] as String? ?? '',
      name: json['name'] as String? ?? '',
      avatarUrl: json['avatarUrl'] as String?,
      role: json['role'] as String? ?? 'member',
      lastReadMessageId: (json['lastReadMessageId'] as num?)?.toInt() ?? 0,
      groupNickname: json['groupNickname'] as String?,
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
  final String? ownerPid;
  final String? announcement;
  final DateTime? announcementAt;
  final String? announcementBy;
  final bool inviteConfirm;
  final String myRole;
  final String? myNicknameInGroup;
  final String? remark;
  final bool muted;
  final bool pinned;
  final bool savedToContacts;
  final bool showMemberNicknames;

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
    this.ownerPid,
    this.announcement,
    this.announcementAt,
    this.announcementBy,
    this.inviteConfirm = false,
    this.myRole = 'member',
    this.myNicknameInGroup,
    this.remark,
    this.muted = false,
    this.pinned = false,
    this.savedToContacts = false,
    this.showMemberNicknames = true,
  });

  bool isOwner(String myPid) =>
      type == 'group' && (myRole == 'owner' || ownerPid == myPid);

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
      ownerPid: json['ownerPid'] as String?,
      announcement: json['announcement'] as String?,
      announcementAt: DateTime.tryParse(json['announcementAt'] as String? ?? ''),
      announcementBy: json['announcementBy'] as String?,
      inviteConfirm: json['inviteConfirm'] == true,
      myRole: json['myRole'] as String? ?? 'member',
      myNicknameInGroup: json['myNicknameInGroup'] as String?,
      remark: json['remark'] as String?,
      muted: json['muted'] == true,
      pinned: json['pinned'] == true,
      savedToContacts: json['savedToContacts'] == true,
      showMemberNicknames: json['showMemberNicknames'] != false,
    );
  }
}

class StickerItem {
  final int id;
  final String? name;
  final String imageUrl;
  final DateTime? createdAt;

  const StickerItem({
    required this.id,
    this.name,
    required this.imageUrl,
    this.createdAt,
  });

  factory StickerItem.fromJson(Map<String, dynamic> json) {
    return StickerItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: json['name'] as String?,
      imageUrl: json['imageUrl'] as String? ?? '',
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
    );
  }
}

class ConversationUpdatedEvent {
  final int conversationId;
  final String reason;

  const ConversationUpdatedEvent({
    required this.conversationId,
    required this.reason,
  });

  factory ConversationUpdatedEvent.fromJson(Map<String, dynamic> json) {
    return ConversationUpdatedEvent(
      conversationId: (json['conversationId'] as num?)?.toInt() ?? 0,
      reason: json['reason'] as String? ?? '',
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
    if (kind == 'sticker') return '[动画表情]';
    if (kind == 'video') return '[视频]';
    if (kind == 'voice') return '[语音]';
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

class ImageAssetSummary {
  final String imageId;
  final String status;
  final String mode;
  final int width;
  final int height;
  final bool originalAvailable;
  final String? thumbnailUrl;
  final int? thumbnailWidth;
  final int? thumbnailHeight;
  final String? previewUrl;
  final int? previewWidth;
  final int? previewHeight;
  final int? previewSizeBytes;
  final String? originalUrl;
  final int? originalSizeBytes;
  final String? originalSha256;
  final String? originalFilename;

  const ImageAssetSummary({
    required this.imageId,
    required this.status,
    required this.mode,
    this.width = 0,
    this.height = 0,
    this.originalAvailable = false,
    this.thumbnailUrl,
    this.thumbnailWidth,
    this.thumbnailHeight,
    this.previewUrl,
    this.previewWidth,
    this.previewHeight,
    this.previewSizeBytes,
    this.originalUrl,
    this.originalSizeBytes,
    this.originalSha256,
    this.originalFilename,
  });

  Map<String, dynamic> toJson() => {
        'imageId': imageId,
        'status': status,
        'mode': mode,
        'width': width,
        'height': height,
        'originalAvailable': originalAvailable,
        'thumbnailUrl': thumbnailUrl,
        'thumbnailWidth': thumbnailWidth,
        'thumbnailHeight': thumbnailHeight,
        'previewUrl': previewUrl,
        'previewWidth': previewWidth,
        'previewHeight': previewHeight,
        'previewSizeBytes': previewSizeBytes,
        'originalUrl': originalUrl,
        'originalSizeBytes': originalSizeBytes,
        'originalSha256': originalSha256,
        'originalFilename': originalFilename,
      };

  factory ImageAssetSummary.fromJson(Map<String, dynamic> json) {
    return ImageAssetSummary(
      imageId: json['imageId'] as String? ?? '',
      status: json['status'] as String? ?? 'READY',
      mode: json['mode'] as String? ?? 'NORMAL',
      width: (json['width'] as num?)?.toInt() ?? 0,
      height: (json['height'] as num?)?.toInt() ?? 0,
      originalAvailable: json['originalAvailable'] == true,
      thumbnailUrl: json['thumbnailUrl'] as String?,
      thumbnailWidth: (json['thumbnailWidth'] as num?)?.toInt(),
      thumbnailHeight: (json['thumbnailHeight'] as num?)?.toInt(),
      previewUrl: json['previewUrl'] as String?,
      previewWidth: (json['previewWidth'] as num?)?.toInt(),
      previewHeight: (json['previewHeight'] as num?)?.toInt(),
      previewSizeBytes: (json['previewSizeBytes'] as num?)?.toInt(),
      originalUrl: json['originalUrl'] as String?,
      originalSizeBytes: (json['originalSizeBytes'] as num?)?.toInt(),
      originalSha256: json['originalSha256'] as String?,
      originalFilename: json['originalFilename'] as String?,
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
  final ImageAssetSummary? imageAsset;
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
    this.imageAsset,
    required this.clientMsgId,
    this.createdAt,
    this.state = MessageState.sent,
    this.replyToId,
    this.replyTo,
    this.recalled = false,
    this.recalledAt,
  });

  bool canRecallNow({String? myPid, DateTime? now}) {
    if (recalled || kind == 'system' || state != MessageState.sent || id <= 0) return false;
    if (myPid != null && senderPid != myPid) return false;
    final created = createdAt;
    if (created == null) return true;
    final ref = now ?? DateTime.now();
    return ref.difference(created) <= const Duration(minutes: 2);
  }

  ReplyPreview toReplyPreview() {
    final text = recalled
        ? ''
        : switch (kind) {
            'image' => '[图片]',
            'sticker' => '[动画表情]',
            'video' => '[视频]',
            'voice' => '[语音]',
            'file' => '[文件] $content',
            _ => content,
          };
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
    ImageAssetSummary? imageAsset,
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
      imageAsset: clearImageUrl ? null : (imageAsset ?? this.imageAsset),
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
        'imageAsset': imageAsset?.toJson(),
        'clientMsgId': clientMsgId,
        'createdAt': createdAt?.toIso8601String(),
        'replyToId': replyToId,
        'replyTo': replyTo?.toJson(),
        'recalled': recalled,
        'recalledAt': recalledAt?.toIso8601String(),
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawReply = json['replyTo'];
    final rawAsset = json['imageAsset'];
    return ChatMessage(
      id: (json['id'] as num?)?.toInt() ?? 0,
      conversationId: (json['conversationId'] as num?)?.toInt() ?? 0,
      senderPid: json['senderPid'] as String? ?? '',
      senderName: json['senderName'] as String? ?? '',
      senderAvatar: json['senderAvatar'] as String?,
      kind: json['kind'] as String? ?? 'text',
      content: json['content'] as String? ?? '',
      imageUrl: json['imageUrl'] as String?,
      imageAsset: rawAsset is Map<String, dynamic>
          ? ImageAssetSummary.fromJson(rawAsset)
          : null,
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
