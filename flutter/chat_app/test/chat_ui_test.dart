import 'package:chat_app/api.dart';
import 'package:chat_app/chat_socket.dart';
import 'package:chat_app/models.dart';
import 'package:chat_app/screens/admin_screen.dart';
import 'package:chat_app/screens/conversations_screen.dart';
import 'package:chat_app/screens/friend_profile_screen.dart';
import 'package:chat_app/screens/group_settings_screen.dart';
import 'package:chat_app/screens/image_preview_screen.dart';
import 'package:chat_app/screens/image_send_editor_screen.dart';
import 'package:chat_app/screens/login_screen.dart';
import 'package:chat_app/screens/profile_edit_screen.dart';
import 'package:chat_app/store.dart';
import 'package:chat_app/theme.dart';
import 'package:chat_app/utils/ui.dart';
import 'package:chat_app/widgets/app_avatar.dart';
import 'package:chat_app/widgets/contacts_sheet.dart';
import 'package:chat_app/widgets/liquid_glass.dart';
import 'package:chat_app/widgets/message_bubble.dart';
import 'package:chat_app/widgets/sheet_parts.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FixtureApi extends ApiClient {
  FixtureApi(AuthStore store)
      : super(baseUrl: 'https://example.org', store: store);

  @override
  Future<UpdateInfo> checkUpdate() async => UpdateInfo.fromJson({});

  @override
  Future<List<Conversation>> conversations() async => [
        Conversation(
            id: 1,
            type: 'single',
            displayName: '林知夏',
            unread: 0,
            lastMessage: '好，那我们明天见！',
            lastMessageAt: DateTime.now(),
            members: [
              Member(pid: 'me', name: '文禾', role: 'owner', lastReadMessageId: 2),
              Member(pid: 'p2', name: '林知夏', role: 'member', lastReadMessageId: 2),
            ]),
        Conversation(
            id: 2,
            type: 'group',
            displayName: '产品设计讨论',
            unread: 103,
            lastMessage: '新版方案已更新',
            lastMessageAt: DateTime.now(),
            members: [
              Member(pid: 'me', name: '文禾', role: 'owner', lastReadMessageId: 2),
              Member(pid: 'p2', name: '小张', role: 'member', lastReadMessageId: 3),
              Member(pid: 'p3', name: '小王', role: 'member', lastReadMessageId: 1),
            ]),
      ];

  final List<OrgGroup> _orgGroups = [
    OrgGroup(id: 10, name: '管理层', sortOrder: 1, memberCount: 1),
    OrgGroup(id: 20, name: '研发部', sortOrder: 2, memberCount: 1),
  ];
  final List<AdminUser> _adminUsers = [
    AdminUser(
      pid: 'p2',
      name: '小张',
      chatId: 'WH-P2000001',
      accountHint: '138****1111',
      groupId: 20,
      groupName: '研发部',
      groupOrder: 1,
    ),
    AdminUser(
      pid: 'p3',
      name: '老王',
      chatId: 'WH-P3000001',
      accountHint: '139****2222',
      groupId: 10,
      groupName: '管理层',
      groupOrder: 0,
    ),
  ];

  @override
  Future<List<StickerItem>> stickers() async => const [];

  @override
  Future<Conversation> conversationDetail(int id) async =>
      (await conversations()).firstWhere((c) => c.id == id);

  @override
  Future<Conversation> updateGroup(int id,
      {String? name, String? announcement, bool? inviteConfirm}) async {
    final base = await conversationDetail(id);
    return Conversation(
      id: base.id,
      type: base.type,
      name: name ?? base.name,
      displayName: name ?? base.displayName,
      unread: base.unread,
      members: base.members,
      ownerPid: 'me',
      myRole: 'owner',
      announcement: announcement ?? base.announcement,
      inviteConfirm: inviteConfirm ?? base.inviteConfirm,
    );
  }

  @override
  Future<Conversation> updateConversationPreferences(
    int id, {
    String? nicknameInGroup,
    String? remark,
    bool? muted,
    bool? pinned,
    bool? savedToContacts,
    bool? showMemberNicknames,
  }) async {
    final base = await conversationDetail(id);
    return Conversation(
      id: base.id,
      type: base.type,
      name: base.name,
      displayName: (remark?.isNotEmpty ?? false) ? remark! : base.displayName,
      unread: base.unread,
      members: base.members,
      ownerPid: 'me',
      myRole: 'owner',
      myNicknameInGroup: nicknameInGroup ?? base.myNicknameInGroup,
      remark: remark ?? base.remark,
      muted: muted ?? base.muted,
      pinned: pinned ?? base.pinned,
      savedToContacts: savedToContacts ?? base.savedToContacts,
      showMemberNicknames: showMemberNicknames ?? base.showMemberNicknames,
    );
  }

  @override
  Future<List<OrgGroup>> orgGroups() async => List.of(_orgGroups);

  @override
  Future<bool> restricted() async => false;

  @override
  Future<List<Contact>> whitelist(String token) async => [];

  @override
  Future<List<OrgGroup>> adminOrgGroups(String token) async =>
      List.of(_orgGroups);

  @override
  Future<OrgGroup> adminCreateOrgGroup(String token, String name) async {
    final g = OrgGroup(
        id: 30 + _orgGroups.length,
        name: name,
        sortOrder: _orgGroups.length + 1);
    _orgGroups.add(g);
    return g;
  }

  @override
  Future<List<OrgGroup>> adminReorderOrgGroups(
      String token, List<int> groupIds) async {
    final byId = {for (final g in _orgGroups) g.id: g};
    final reordered = [
      for (var i = 0; i < groupIds.length; i++)
        if (byId.containsKey(groupIds[i]))
          OrgGroup(
            id: byId[groupIds[i]]!.id,
            name: byId[groupIds[i]]!.name,
            sortOrder: i + 1,
            memberCount: byId[groupIds[i]]!.memberCount,
          ),
    ];
    _orgGroups
      ..clear()
      ..addAll(reordered);
    return List.of(_orgGroups);
  }

  @override
  Future<List<AdminUser>> adminUsers(String token, {String q = ''}) async =>
      List.of(_adminUsers);

  @override
  Future<AdminUser> adminAssignUserGroup(
      String token, String pid, int? groupId) async {
    final idx = _adminUsers.indexWhere((u) => u.pid == pid);
    final old = _adminUsers[idx];
    final g = _orgGroups.where((x) => x.id == groupId).firstOrNull;
    final updated = AdminUser(
      pid: old.pid,
      name: old.name,
      chatId: old.chatId,
      accountHint: old.accountHint,
      groupId: g?.id,
      groupName: g?.name,
    );
    _adminUsers[idx] = updated;
    return updated;
  }

  @override
  Future<void> adminDeactivateUser(String token, String pid) async {
    _adminUsers.removeWhere((u) => u.pid == pid);
  }

  @override
  Future<List<Contact>> contacts(String query) async => [
        Contact(
          pid: 'p3',
          name: '老王',
          bio: '统筹业务',
          groupId: 10,
          groupName: '管理层',
          groupOrder: 0,
        ),
        Contact(
          pid: 'p2',
          name: '小张',
          bio: '喜欢简洁设计',
          gender: 'female',
          region: '上海',
          groupId: 20,
          groupName: '研发部',
          groupOrder: 1,
          createdAt: DateTime(2026, 1, 12),
        ),
      ];

  @override
  Future<UserProfile> myProfile() async => UserProfile(
        pid: 'me',
        name: '文禾',
        bio: 'Hi there',
        region: '北京',
        chatId: 'WH-ME000001',
        accountHint: '182****0000',
        self: true,
      );

  @override
  Future<UserProfile> userProfile(String pid) async => UserProfile(
        pid: pid,
        name: '小张',
        bio: '喜欢简洁设计',
        gender: 'female',
        region: '上海',
        chatId: 'WH-P2000001',
        createdAt: DateTime(2026, 1, 12),
      );

  @override
  Future<MessagePage> messages(int conversationId,
      {int? beforeId, int size = 50}) async {
    final now = DateTime.now();
    return MessagePage(messages: [
      for (var i = 1; i <= 2; i++)
        ChatMessage(
            id: i,
            conversationId: conversationId,
            senderPid: 'p2',
            senderName: '小张',
            kind: i == 1 ? 'text' : 'file',
            content: i == 1 ? '请查收' : '${"文件名" * 20}.pdf',
            clientMsgId: '$i',
            createdAt: now),
    ], hasMore: false);
  }

  @override
  Future<void> markRead(int conversationId, int messageId) async {}

  @override
  Future<ChatMessage> sendText(int conversationId, String content,
          {String? clientMsgId, int? replyToId}) async =>
      ChatMessage(
          id: 3,
          conversationId: conversationId,
          senderPid: 'me',
          senderName: '我',
          kind: 'text',
          content: content,
          clientMsgId: clientMsgId!,
          createdAt: DateTime.now(),
          replyToId: replyToId,
          replyTo: replyToId == null
              ? null
              : const ReplyPreview(
                  id: 1,
                  senderPid: 'p2',
                  senderName: '小张',
                  kind: 'text',
                  content: '请查收',
                ));

  @override
  Future<ChatMessage> recallMessage(int messageId) async => ChatMessage(
      id: messageId,
      conversationId: 1,
      senderPid: 'me',
      senderName: '我',
      kind: 'text',
      content: '',
      clientMsgId: 'recalled-$messageId',
      createdAt: DateTime.now(),
      recalled: true,
      recalledAt: DateTime.now());
}

class FixtureSocket extends ChatSocket {
  FixtureSocket(ApiClient api) : super(api: api);

  @override
  String get lastStatus => 'connected';
  @override
  Future<void> connect() async {}
}

Future<AuthStore> fixtureStore() async {
  SharedPreferences.setMockInitialValues(
      {'chat.myPid': 'me', 'chat.myName': '文禾'});
  final store = AuthStore();
  await store.init();
  return store;
}

void main() {
  Future<void> openList(WidgetTester tester, {double scale = 1}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final store = await fixtureStore();
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: ConversationsScreen(
          store: store,
          createSocket: (store) => FixtureSocket(FixtureApi(store))),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('Search matches members, clears, and restores the unread counter',
      (tester) async {
    await openList(tester, scale: 1.3);
    expect(
        find.byWidgetPredicate(
            (w) => w is Text && w.semanticsLabel == '103 条未读消息'),
        findsOneWidget);
    expect(find.text('99+'), findsNWidgets(2));
    await tester.enterText(find.byType(TextField), '小张');
    await tester.pumpAndSettle(const Duration(milliseconds: 150));
    expect(find.text('林知夏'), findsNothing);
    expect(find.text('产品设计讨论'), findsOneWidget);
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle(const Duration(milliseconds: 150));
    expect(find.text('林知夏'), findsOneWidget);
  });

  testWidgets('The group picker scrolls above a raised keyboard',
      (tester) async {
    await openList(tester, scale: 1.3);
    await tester.tap(find.byTooltip('开始新对话'));
    await tester.pumpAndSettle();
    // 微信风格右上角「+」深色菜单：含发起群聊、发起单聊、扫一扫、管理面板，明确不含收付款
    expect(find.text('发起群聊'), findsOneWidget);
    expect(find.text('发起单聊'), findsOneWidget);
    expect(find.text('扫一扫'), findsOneWidget);
    expect(find.text('管理面板'), findsOneWidget);
    expect(find.text('收付款'), findsNothing);
    await tester.tap(find.text('发起群聊'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 315);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '新群');
    await tester.drag(
        find.descendant(
            of: find.byType(ContactsSheet),
            matching: find.byType(CustomScrollView)),
        const Offset(0, -320));
    await tester.pumpAndSettle();
    await tester.tap(find.text('老王'));
    await tester.pumpAndSettle();
    expect(find.text('创建群聊（1）'), findsOneWidget);
    expect(tester.getBottomRight(find.byType(FilledButton)).dy,
        lessThanOrEqualTo(325));
  });

  testWidgets('Direct conversations keep call actions and send multiline text',
      (tester) async {
    await openList(tester);
    await tester.tap(find.text('林知夏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('语音通话'), findsOneWidget);
    expect(find.byTooltip('视频通话'), findsOneWidget);
    // 单聊顶栏 + 对方消息气泡头像（2 个 AppAvatar）
    expect(find.byType(AppAvatar), findsNWidgets(2));
    // 微信风格底栏：空输入时展示「语音切换」「表情」「+ 更多功能」，隐藏发送按钮
    expect(find.byTooltip('切换语音输入'), findsOneWidget);
    expect(find.byTooltip('表情与自定义表情包'), findsOneWidget);
    expect(find.byTooltip('更多功能'), findsOneWidget);
    expect(find.byTooltip('发送'), findsNothing);
    // 切换至语音输入模式展示「按住 说话」并可切回文字输入
    await tester.tap(find.byTooltip('切换语音输入'));
    await tester.pumpAndSettle();
    expect(find.text('按住 说话'), findsOneWidget);
    await tester.tap(find.byTooltip('切换文字输入'));
    await tester.pumpAndSettle();
    expect(find.text('按住 说话'), findsNothing);
    // 输入文字后最右侧「+」平滑切换为微信风格「发送」按钮
    await tester.enterText(find.byType(TextField), '第一行\n第二行');
    await tester.pumpAndSettle();
    expect(find.byTooltip('发送'), findsOneWidget);
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(find.text('第一行\n第二行'), findsOneWidget);
    // 发送我方消息后新增我方右侧头像（共 3 个 AppAvatar）
    expect(find.byType(AppAvatar), findsNWidgets(3));
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    // 点击「+」展开微信风格功能面板（相册 / 拍摄 / 文件 / 语音通话 / 视频通话），并验证拍摄入口
    await tester.tap(find.byTooltip('更多功能'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wx-plus-tray')), findsOneWidget);
    expect(find.text('相册'), findsOneWidget);
    expect(find.text('拍摄'), findsOneWidget);
    expect(find.text('文件'), findsOneWidget);
    await tester.tap(find.text('拍摄'));
    await tester.pumpAndSettle();
    expect(find.text('拍摄照片'), findsOneWidget);
    expect(find.text('拍摄视频（15 秒内）'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    // 消息列表展示区域严格位于输入框上方，滚动时绝不穿过打字框
    final listBottom = tester.getBottomLeft(find.byType(ListView)).dy;
    final inputTop =
        tester.getTopLeft(find.byKey(const ValueKey('chat-input-bar'))).dy;
    expect(listBottom, lessThanOrEqualTo(inputTop));
  });

  testWidgets(
      'Group messages share sender label and avatar at large font scale',
      (tester) async {
    await openList(tester, scale: 1.3);
    await tester.tap(find.text('产品设计讨论'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('视频通话'), findsNothing);
    expect(find.text('小张'), findsOneWidget);
    expect(find.byType(AppAvatar), findsNWidgets(2));
    expect(find.byType(MessageBubble), findsNWidgets(2));
    expect(find.text('另存为'), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 285);
    await tester.enterText(find.byType(TextField), '文字消息' * 20);
    await tester.pumpAndSettle();
    expect(
        tester.getBottomRight(find.byTooltip('发送')).dy, lessThanOrEqualTo(355));
  });

  testWidgets(
      'A failed message in a cluster retains retry and a complete emoji initial',
      (tester) async {
    var retried = false;
    await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
            body: Column(
          children: [
            const AppAvatar(name: '👩‍💻小张'),
            MessageBubble(
                message: ChatMessage(
                    id: -1,
                    conversationId: 1,
                    senderPid: 'me',
                    senderName: '我',
                    kind: 'text',
                    content: '重发',
                    clientMsgId: 'a',
                    state: MessageState.failed),
                mine: true,
                showTime: false,
                onRetry: () => retried = true),
          ],
        ))));
    expect(find.text('👩‍💻'), findsOneWidget);
    expect(find.text('发送失败，点击重试'), findsOneWidget);
    await tester.tap(find.text('重发'));
    expect(retried, isTrue);
  });

  testWidgets('Login fits a short viewport and supports password reveal',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 440);
    addTearDown(tester.view.reset);
    final store = await fixtureStore();
    await tester.pumpWidget(
        MaterialApp(theme: buildAppTheme(), home: LoginScreen(store: store)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('显示密码'));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField).last).obscureText,
        isFalse);
  });

  testWidgets('Contacts tab lists friends and opens FriendProfileScreen',
      (tester) async {
    await openList(tester);
    await tester.tap(find.text('通讯录'));
    await tester.pumpAndSettle();
    expect(find.text('新建群聊'), findsOneWidget);
    expect(find.text('小张'), findsOneWidget);
    expect(find.text('喜欢简洁设计'), findsOneWidget);
    await tester.tap(find.text('小张'));
    await tester.pumpAndSettle();
    expect(find.byType(FriendProfileScreen), findsOneWidget);
    expect(find.text('聊天号：WH-P2000001'), findsOneWidget);
    expect(find.text('发消息'), findsOneWidget);
    expect(find.text('上海'), findsOneWidget);
  });

  testWidgets('Login screen supports switching to in-app registration tab',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final store = await fixtureStore();
    await tester.pumpWidget(
        MaterialApp(theme: buildAppTheme(), home: LoginScreen(store: store)));
    await tester.pumpAndSettle();
    expect(find.text('登录'), findsNWidgets(2));
    expect(find.text('注册'), findsOneWidget);
    await tester.tap(find.text('注册'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('获取验证码'), findsOneWidget);
    expect(find.text('注册并登录'), findsOneWidget);
  });

  testWidgets('Me tab shows clean WeChat-style profile hub and opens Personal Info',
      (tester) async {
    await openList(tester);
    await tester.tap(find.text('我'));
    await tester.pumpAndSettle();
    expect(find.text('文禾'), findsOneWidget);
    expect(find.text('聊天号：WH-ME000001'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    await tester.tap(find.text('文禾'));
    await tester.pumpAndSettle();
    expect(find.byType(ProfileEditScreen), findsOneWidget);
    expect(find.text('个人信息'), findsOneWidget);
    expect(find.text('头像'), findsOneWidget);
    expect(find.text('名字'), findsOneWidget);
    expect(find.text('性别'), findsOneWidget);
    expect(find.text('地区'), findsOneWidget);
    expect(find.text('个性签名'), findsOneWidget);
  });

  testWidgets('Logout confirmation sheet uses AppSheet surface and centered handle',
      (tester) async {
    await openList(tester);
    await tester.tap(find.text('我'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(find.byType(AppSheet), findsOneWidget);
    expect(find.text('退出后需要重新输入账号密码，聊天记录不会丢失。'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    final handleBox = tester.getSize(
      find.descendant(of: find.byType(SheetHandle), matching: find.byType(Container)),
    );
    expect(handleBox.width, 38.0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AppSheet), findsNothing);
  });

  testWidgets('Chat supports quote reply, recall, group read receipts and in-chat search',
      (tester) async {
    await openList(tester);
    await tester.tap(find.text('产品设计讨论'));
    await tester.pumpAndSettle();

    // 长按对方消息 -> 引用回复
    await tester.longPress(find.text('请查收'));
    await tester.pumpAndSettle();
    expect(find.text('回复'), findsOneWidget);
    expect(find.text('撤回消息'), findsNothing);
    await tester.tap(find.text('回复'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reply-compose-bar')), findsOneWidget);

    await tester.enterText(find.byType(TextField), '好的我马上看');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(find.text('好的我马上看'), findsOneWidget);
    // 群聊细化已读回执（p2 lastRead=3, p3 lastRead=1 -> 1 人已读），点击弹出详情
    expect(find.text('1 人已读'), findsOneWidget);
    await tester.tap(find.text('1 人已读'));
    await tester.pumpAndSettle();
    expect(find.text('消息已读详情'), findsOneWidget);
    expect(find.text('已读（1）'), findsOneWidget);
    expect(find.text('未读（1）'), findsOneWidget);
    Navigator.of(tester.element(find.text('消息已读详情'))).pop();
    await tester.pumpAndSettle();

    // 站内本地搜索
    await tester.tap(find.byTooltip('搜索聊天记录'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '马上看');
    await tester.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);
    await tester.tap(find.byTooltip('搜索聊天记录'));
    await tester.pumpAndSettle();

    // 长按自己消息 -> 撤回消息
    await tester.longPress(find.text('好的我马上看'));
    await tester.pumpAndSettle();
    expect(find.text('撤回消息'), findsOneWidget);
    await tester.tap(find.text('撤回消息'));
    await tester.pumpAndSettle();
    expect(find.text('你撤回了一条消息'), findsOneWidget);
  });

  testWidgets(
      'Contacts directory follows admin flat group order and AdminScreen manages groups & users',
      (tester) async {
    await openList(tester);
    // 通讯录严格按管理员扁平顺序分组（管理层在研发部之前）
    await tester.tap(find.text('通讯录'));
    await tester.pumpAndSettle();
    expect(find.text('管理层 · 1'), findsOneWidget);
    expect(find.text('研发部 · 1'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('管理层 · 1')).dy,
      lessThan(tester.getTopLeft(find.text('研发部 · 1')).dy),
    );

    // 打开企业管理员设置并验证创建分组、顺序调整、员工指派分组与注销用户
    final store = await fixtureStore();
    final api = FixtureApi(store);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: AdminScreen(api: api),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'secret-admin');
    await tester.tap(find.text('验证并进入管理'));
    await tester.pumpAndSettle();

    expect(find.text('管理层'), findsOneWidget);
    expect(find.text('研发部'), findsOneWidget);

    // 添加新分组
    await tester.enterText(find.byType(TextField), '产品部');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(find.text('产品部'), findsOneWidget);

    // 切换至员工管理：修改分组 + 注销用户
    await tester.tap(find.text('员工管理'));
    await tester.pumpAndSettle();
    expect(find.text('小张'), findsOneWidget);
    expect(find.text('老王'), findsOneWidget);

    await tester.tap(find.byTooltip('注销用户').first);
    await tester.pumpAndSettle();
    expect(find.text('确认注销'), findsOneWidget);
    await tester.tap(find.text('确认注销'));
    await tester.pumpAndSettle();
    expect(find.text('小张'), findsNothing);
    expect(find.text('老王'), findsOneWidget);
  });

  testWidgets('ChatScreen opens WeChat-style Emoji/Sticker panel and GroupSettingsScreen',
      (tester) async {
    await openList(tester);
    await tester.tap(find.text('产品设计讨论'));
    await tester.pumpAndSettle();

    // 打开表情与自定义表情包面板，验证最近使用、所有表情及自定义标签页
    await tester.tap(find.byTooltip('表情与自定义表情包'));
    await tester.pumpAndSettle();
    expect(find.text('最近使用'), findsOneWidget);
    expect(find.text('所有表情'), findsOneWidget);

    await tester.tap(find.byTooltip('自定义表情包'));
    await tester.pumpAndSettle();
    expect(find.textContaining('添加的表情'), findsOneWidget);

    // 打开群聊更多信息页，验证群成员网格、群名称/公告/二维码/开关/退出群聊
    await tester.tap(find.byTooltip('群聊信息'));
    await tester.pumpAndSettle();
    expect(find.byType(GroupSettingsScreen), findsOneWidget);
    expect(find.text('群聊名称'), findsOneWidget);
    expect(find.text('群公告'), findsOneWidget);
    expect(find.text('群二维码'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('退出群聊'),
      300,
      scrollable: find.descendant(
        of: find.byType(GroupSettingsScreen),
        matching: find.byType(Scrollable),
      ).first,
    );
    expect(find.text('消息免打扰'), findsOneWidget);
    expect(find.text('置顶聊天'), findsOneWidget);
    expect(find.text('清空聊天记录'), findsOneWidget);
    expect(find.text('退出群聊'), findsOneWidget);
  });

  testWidgets('ImagePreviewScreen supports full-screen zoom and video bubble plays',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    var videoTapped = false;
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: MessageBubble(
          message: ChatMessage(
            id: 99,
            conversationId: 1,
            senderPid: 'p2',
            senderName: '林知夏',
            kind: 'video',
            content: '12',
            imageUrl: 'https://wenheblue.cn/oss-img/chat/2026/12/sample.mp4',
            clientMsgId: 'vid-99',
            createdAt: DateTime.now(),
          ),
          mine: false,
          group: false,
          showAvatar: true,
          onVideoTap: () => videoTapped = true,
        ),
      ),
    ));
    await tester.pump();
    // 单聊非群聊也正常渲染左侧头像和视频时长角标
    expect(find.byType(AppAvatar), findsOneWidget);
    expect(find.text('0:12'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    expect(videoTapped, isTrue);

    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: const ImagePreviewScreen(
        url: 'https://example.org/test1.png',
        heroTag: 'test-hero-1',
        items: [
          ImagePreviewItem(
            url: 'https://example.org/test1.png',
            heroTag: 'test-hero-1',
          ),
          ImagePreviewItem(
            url: 'https://example.org/test2.png',
            heroTag: 'test-hero-2',
          ),
        ],
        initialIndex: 0,
      ),
    ));
    await tester.pump();
    final iv = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(iv.minScale, 1.0);
    expect(iv.maxScale, 6.0);
    // 1.0x 适应窗口时禁止单指拖动乱移，并将水平拖动交给 PageView 左右切换图片
    expect(iv.panEnabled, isFalse);
    expect(iv.boundaryMargin, EdgeInsets.zero);
    expect(find.text('1 / 2'), findsOneWidget);
    // 微信风格看图：无中央悬浮 100% 胶囊和「还原」条，底部展示旋转/保存/关闭圆形按钮
    expect(find.text('100%'), findsNothing);
    expect(find.text('还原'), findsNothing);
    expect(find.byTooltip('旋转 90°'), findsOneWidget);
    expect(find.byTooltip('保存图片'), findsOneWidget);
    expect(find.byTooltip('关闭'), findsOneWidget);
    // 验证底部按钮位于屏幕底栏区域而非屏幕中央
    final closePos = tester.getCenter(find.byTooltip('关闭'));
    expect(closePos.dy, greaterThan(720));
    await tester.tap(find.byTooltip('旋转 90°'));
    await tester.pumpAndSettle();
    final rot = tester.widget<RotatedBox>(find.byType(RotatedBox));
    expect(rot.quarterTurns, 1);
    // 左右滑动切换至第 2 张图片
    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets('AppAvatar renders WeChat 1..9 member collage for default group avatars',
      (tester) async {
    expect(AppAvatar.groupRowCounts(1), [1]);
    expect(AppAvatar.groupRowCounts(2), [2]);
    expect(AppAvatar.groupRowCounts(3), [1, 2]);
    expect(AppAvatar.groupRowCounts(4), [2, 2]);
    expect(AppAvatar.groupRowCounts(5), [2, 3]);
    expect(AppAvatar.groupRowCounts(6), [3, 3]);
    expect(AppAvatar.groupRowCounts(7), [1, 3, 3]);
    expect(AppAvatar.groupRowCounts(8), [2, 3, 3]);
    expect(AppAvatar.groupRowCounts(9), [3, 3, 3]);

    final members5 = [
      for (var i = 1; i <= 5; i++)
        Member(pid: 'u$i', name: '成员$i', role: i == 1 ? 'owner' : 'member'),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AppAvatar(
          name: '测试群',
          isGroup: true,
          size: 50,
          groupMembers: members5,
        ),
      ),
    ));
    expect(find.byKey(const ValueKey('wx-group-avatar-5')), findsOneWidget);
    expect(find.byIcon(Icons.people_alt_outlined), findsNothing);
  });

  test('AppAvatar.thumbnailUrl optimizes Aliyun OSS avatars only', () {
    const raw =
        'https://myweb-wenhe.oss-cn-beijing.aliyuncs.com/avatar/2026/a.jpg';
    expect(
      AppAvatar.thumbnailUrl(raw),
      '$raw?x-oss-process=image/resize,m_fill,w_256,h_256/quality,q_82',
    );
    expect(
      AppAvatar.thumbnailUrl('https://example.com/a.jpg'),
      'https://example.com/a.jpg',
    );
    expect(AppAvatar.thumbnailUrl('  '), isEmpty);
  });

  testWidgets('ImageSendEditorScreen renders WeChat edit/original/send bar and voice bubble plays',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    var voiceTapped = false;
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: MessageBubble(
          message: ChatMessage(
            id: 101,
            conversationId: 1,
            senderPid: 'p2',
            senderName: '林知夏',
            kind: 'voice',
            content: '8',
            imageUrl: 'https://wenheblue.cn/oss-img/chat/2026/12/sample.m4a',
            clientMsgId: 'voice-101',
            createdAt: DateTime.now(),
          ),
          mine: false,
          group: false,
          showAvatar: true,
          onVoiceTap: () => voiceTapped = true,
        ),
      ),
    ));
    expect(find.text('8"'), findsOneWidget);
    await tester.tap(find.text('8"'));
    expect(voiceTapped, isTrue);

    ImageSendResult? result;
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Builder(
        builder: (ctx) => Center(
          child: ElevatedButton(
            onPressed: () async {
              result = await Navigator.of(ctx).push<ImageSendResult>(
                MaterialPageRoute(
                  builder: (_) => const ImageSendEditorScreen(
                    filePath: '/tmp/nonexistent_preview.jpg',
                    initialFileSize: 204800,
                    allowOriginal: true,
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('wx-image-send-bar')), findsOneWidget);
    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('原图'), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);

    // 点击「编辑」进入画笔/马赛克/文字/旋转/裁剪工具栏再返回
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('画笔'), findsOneWidget);
    expect(find.text('马赛克'), findsOneWidget);
    expect(find.text('文字'), findsOneWidget);
    expect(find.text('旋转'), findsOneWidget);
    expect(find.text('裁剪'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // 勾选「原图」并点击「发送」
    await tester.tap(find.byKey(const ValueKey('wx-original-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('原图 (200.0 KB)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('wx-image-send-btn')));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.sendOriginal, isTrue);
    expect(result!.edited, isFalse);
  });
}
