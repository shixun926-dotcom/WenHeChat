import 'package:chat_app/api.dart';
import 'package:chat_app/chat_socket.dart';
import 'package:chat_app/models.dart';
import 'package:chat_app/screens/conversations_screen.dart';
import 'package:chat_app/screens/friend_profile_screen.dart';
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

  @override
  Future<List<Contact>> contacts(String query) async => [
        Contact(
          pid: 'p2',
          name: '小张',
          bio: '喜欢简洁设计',
          gender: 'female',
          region: '上海',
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
    await tester.tap(find.text('新建群聊'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 315);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '新群');
    await tester.drag(
        find.descendant(
            of: find.byType(ContactsSheet),
            matching: find.byType(CustomScrollView)),
        const Offset(0, -220));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小张'));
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
    expect(find.byType(AppAvatar), findsOneWidget);
    expect(
        tester
            .widget<SpringTap>(
                find.widgetWithIcon(SpringTap, Icons.arrow_upward_rounded))
            .onTap,
        isNull);
    await tester.enterText(find.byType(TextField), '第一行\n第二行');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(find.text('第一行\n第二行'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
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
}
