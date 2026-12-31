import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../api.dart';
import '../models.dart';
import '../store.dart';
import '../theme.dart';
import '../utils/ui.dart';

/// 微信风格底部表情与自定义表情包面板：支持最近使用、全部表情、搜索与云端自定义表情包上传/发送/删除。
class EmojiStickerPanel extends StatefulWidget {
  final ApiClient api;
  final AuthStore store;
  final ValueChanged<String> onEmojiSelected;
  final ValueChanged<StickerItem> onStickerSelected;

  const EmojiStickerPanel({
    super.key,
    required this.api,
    required this.store,
    required this.onEmojiSelected,
    required this.onStickerSelected,
  });

  @override
  State<EmojiStickerPanel> createState() => _EmojiStickerPanelState();
}

class _EmojiStickerPanelState extends State<EmojiStickerPanel> {
  static const List<(String, String)> _allEmojis = [
    ('🙂', '微笑 礼貌'), ('😊', '开心 愉快 笑'), ('😁', '呲牙 大笑'), ('😄', '哈哈 开心'),
    ('😂', '笑哭 破涕为笑'), ('🤣', '笑翻 哈哈'), ('🥰', '喜欢 爱心'), ('😍', '色 花痴'),
    ('😘', '飞吻 亲亲'), ('😉', '眨眼 调皮'), ('😋', '馋 好吃'), ('😛', '吐舌 调皮'),
    ('😜', '鬼脸 淘气'), ('🤪', '滑稽 搞怪'), ('🥳', '庆祝 派对'), ('😎', '酷 墨镜'),
    ('🤩', '星星眼 崇拜'), ('🤗', '拥抱 抱抱'), ('🤭', '偷笑 捂嘴'), ('🤫', '嘘 安静'),
    ('🤔', '思考 疑问'), ('🫡', '敬礼 收到 好的'), ('😏', '坏笑 得意'), ('😒', '无语 白眼'),
    ('🙄', '白眼 呵呵'), ('😬', '尴尬 咧嘴'), ('😌', '安心 释然'), ('😔', '失落 难过'),
    ('😪', '困 睡觉'), ('😴', '睡觉 晚安'), ('😷', '口罩 生病'), ('🤒', '发烧 感冒'),
    ('🤕', '受伤 头疼'), ('🤢', '恶心 想吐'), ('🤮', '呕吐'), ('🤧', '打喷嚏'),
    ('🥵', '热 出汗'), ('🥶', '冷 发抖'), ('😵', '晕 眩晕'), ('🤯', '震惊 裂开'),
    ('🤠', '牛仔 酷'), ('🥺', '可怜 委屈 拜托'), ('🥹', '感动 含泪'), ('😢', '流泪 伤心'),
    ('😭', '大哭 泪崩'), ('😱', '惊恐 吓死'), ('😖', '纠结 痛苦'), ('😣', '忍耐'),
    ('😞', '失望 沮丧'), ('😓', '汗 尴尬'), ('😩', '累 疲惫'), ('😫', '抓狂 崩溃'),
    ('🥱', '哈欠 困'), ('😤', '傲娇 生气'), ('😡', '愤怒 生气 发火'), ('🤬', '发怒'),
    ('😈', '恶魔 坏笑'), ('💀', '骷髅 笑死'), ('🤡', '小丑 尴尬'), ('💩', '便便'),
    ('👍', '赞 点赞 棒'), ('👎', '踩 差评'), ('👏', '鼓掌 好棒'), ('🙌', '举手 欢呼'),
    ('🤝', '握手 合作'), ('🙏', '拜托 谢谢 感谢'), ('👌', 'ok 好的'), ('✌️', '耶 胜利'),
    ('🤞', '加油 好运'), ('🫶', '比心 爱你'), ('💪', '加油 努力'), ('👋', '再见 挥手'),
    ('👊', '拳头 碰拳'), ('✊', '握拳 加油'), ('👀', '围观 偷看'), ('❤️', '爱心 红心 喜欢'),
    ('🧡', '橙心'), ('💛', '黄心'), ('💚', '绿心'), ('💙', '蓝心'),
    ('💔', '心碎'), ('💯', '满分 100'), ('🔥', '火 热门 厉害'), ('✨', '闪亮 星星'),
    ('⚡', '闪电 快'), ('💥', '爆炸'), ('🎉', '庆祝 礼花'), ('🎊', '彩带 祝贺'),
    ('🎁', '礼物 惊喜'), ('🎈', '气球 派对'), ('🎂', '蛋糕 生日'), ('🌹', '玫瑰 鲜花'),
    ('🌸', '樱花'), ('🍀', '幸运'), ('🌈', '彩虹'), ('☕', '咖啡 加班'),
    ('🍵', '喝茶 休息'), ('🍺', '啤酒 干杯'), ('🐱', '猫 猫咪 可爱'), ('🐶', '狗 狗狗'),
    ('🐼', '熊猫'), ('💡', '灵感 想法'), ('📌', '置顶 重点'), ('✅', '完成 通过'),
  ];

  final _searchCtrl = TextEditingController();
  int _tab = 1; // 0: 搜索, 1: 默认表情, 2: 自定义表情包
  List<StickerItem> _stickers = [];
  bool _loadingStickers = false;
  bool _uploading = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(() {
      if (mounted) setState(() => _query = _searchCtrl.text.trim().toLowerCase());
    });
    _loadStickers();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadStickers() async {
    if (_loadingStickers) return;
    setState(() => _loadingStickers = true);
    try {
      final list = await widget.api.stickers();
      if (mounted) setState(() => _stickers = list);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingStickers = false);
    }
  }

  Future<void> _pickAndUploadSticker() async {
    if (_uploading) return;
    XFile? picked;
    try {
      picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    } catch (_) {
      if (mounted) showAppSnack(context, '无法打开相册，请检查系统权限');
      return;
    }
    if (picked == null) return;
    setState(() => _uploading = true);
    try {
      final saved = await widget.api.uploadSticker(picked.path, name: picked.name.replaceAll(RegExp(r'\.[^.]+$'), ''));
      if (!mounted) return;
      setState(() {
        _stickers = [saved, ..._stickers.where((s) => s.id != saved.id)];
        _tab = 2;
      });
      showAppSnack(context, '已添加到自定义表情包');
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _confirmDeleteSticker(StickerItem s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移除表情包'),
        content: const Text('确定从自定义表情包中移除此表情？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.crit),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.api.deleteSticker(s.id);
      if (mounted) {
        setState(() => _stickers = _stickers.where((x) => x.id != s.id).toList());
        showAppSnack(context, '已移除表情包');
      }
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message);
    }
  }

  void _pickEmoji(String ch) {
    widget.store.recordRecentEmoji(ch);
    widget.onEmojiSelected(ch);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 300,
      decoration: const BoxDecoration(
        color: Color(0xFFFAFAFC),
        border: Border(top: BorderSide(color: AppColors.separator, width: 0.5)),
      ),
      child: Column(
        children: [
          if (_tab == 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: TextField(
                controller: _searchCtrl,
                style: const TextStyle(fontSize: 13.5),
                decoration: InputDecoration(
                  hintText: '搜索表情或自定义表情包名称…',
                  isDense: true,
                  filled: true,
                  fillColor: AppColors.fill2,
                  prefixIcon: const Icon(Icons.search_rounded, size: 18, color: AppColors.slate500),
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
          Expanded(child: _buildBody()),
          _buildFooter(),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_tab == 1) {
      final recent = widget.store.recentEmojis;
      return ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        children: [
          if (recent.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.only(left: 4, bottom: 6),
              child: Text('最近使用',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.slate500)),
            ),
            _emojiGrid(recent),
            const SizedBox(height: 10),
          ],
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 6),
            child: Text('所有表情',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.slate500)),
          ),
          _emojiGrid(_allEmojis.map((e) => e.$1).toList()),
        ],
      );
    }

    if (_tab == 2) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Row(
              children: [
                Text('添加的表情（${_stickers.length}）',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.slate500)),
                const Spacer(),
                Text(_uploading ? '上传中…' : '长按表情可移除',
                    style: const TextStyle(fontSize: 11, color: AppColors.label3)),
              ],
            ),
          ),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            itemCount: _stickers.length + 1,
            itemBuilder: (ctx, i) {
              if (i == 0) {
                return InkWell(
                  onTap: _uploading ? null : _pickAndUploadSticker,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    decoration: BoxDecoration(
                      color: AppColors.fill2,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.separator, width: 1),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_uploading)
                          const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        else
                          const Icon(Icons.add_rounded, size: 26, color: AppColors.slate500),
                        const SizedBox(height: 2),
                        const Text('添加', style: TextStyle(fontSize: 11, color: AppColors.slate500)),
                      ],
                    ),
                  ),
                );
              }
              final s = _stickers[i - 1];
              return _stickerTile(s);
            },
          ),
          if (_stickers.isEmpty && !_loadingStickers)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: Text(
                '点击「+」从相册上传表情包，或长按聊天中的图片选择「存为表情」',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.slate500),
              ),
            ),
        ],
      );
    }

    // Search tab
    final matchedEmojis = _query.isEmpty
        ? _allEmojis.take(32).map((e) => e.$1).toList()
        : _allEmojis
            .where((e) => e.$1.contains(_query) || e.$2.toLowerCase().contains(_query))
            .map((e) => e.$1)
            .toList();
    final matchedStickers = _query.isEmpty
        ? _stickers.take(8).toList()
        : _stickers.where((s) => (s.name ?? '').toLowerCase().contains(_query)).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      children: [
        if (matchedEmojis.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(_query.isEmpty ? '热门表情' : '匹配表情（${matchedEmojis.length}）',
                style: const TextStyle(fontSize: 12, color: AppColors.slate500)),
          ),
          _emojiGrid(matchedEmojis),
        ],
        if (matchedStickers.isNotEmpty) ...[
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text('自定义表情包（${matchedStickers.length}）',
                style: const TextStyle(fontSize: 12, color: AppColors.slate500)),
          ),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 4,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            itemCount: matchedStickers.length,
            itemBuilder: (_, i) => _stickerTile(matchedStickers[i]),
          ),
        ],
        if (matchedEmojis.isEmpty && matchedStickers.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Text('没有找到匹配的表情或表情包',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: AppColors.slate500)),
          ),
      ],
    );
  }

  Widget _emojiGrid(List<String> items) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 8,
        mainAxisSpacing: 4,
        crossAxisSpacing: 2,
      ),
      itemCount: items.length,
      itemBuilder: (_, i) {
        final ch = items[i];
        return InkWell(
          onTap: () => _pickEmoji(ch),
          borderRadius: BorderRadius.circular(8),
          child: Center(child: Text(ch, style: const TextStyle(fontSize: 24))),
        );
      },
    );
  }

  Widget _stickerTile(StickerItem s) {
    return InkWell(
      onTap: () => widget.onStickerSelected(s),
      onLongPress: () => _confirmDeleteSticker(s),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.line2, width: 0.6),
        ),
        child: Image.network(
          s.imageUrl,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) =>
              const Icon(Icons.broken_image_outlined, size: 22, color: AppColors.slate400),
        ),
      ),
    );
  }

  Widget _buildFooter() {
    Widget tabBtn(int idx, IconData icon, String tip) {
      final active = _tab == idx;
      return IconButton(
        tooltip: tip,
        onPressed: () {
          setState(() => _tab = idx);
          if (idx == 2) _loadStickers();
        },
        icon: Icon(icon, size: 21, color: active ? AppColors.accentText : AppColors.slate500),
        style: IconButton.styleFrom(
          backgroundColor: active ? AppColors.fill2 : Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
          minimumSize: const Size(38, 34),
          padding: EdgeInsets.zero,
        ),
      );
    }

    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.separator, width: 0.5)),
      ),
      child: Row(
        children: [
          tabBtn(0, Icons.search_rounded, '搜索表情'),
          const SizedBox(width: 4),
          tabBtn(1, Icons.sentiment_satisfied_alt_rounded, '默认表情'),
          const SizedBox(width: 4),
          tabBtn(2, Icons.favorite_border_rounded, '自定义表情包'),
          const Spacer(),
          IconButton(
            tooltip: '添加自定义表情包',
            onPressed: _uploading ? null : _pickAndUploadSticker,
            icon: const Icon(Icons.add_rounded, size: 22, color: AppColors.slate600),
            style: IconButton.styleFrom(
              minimumSize: const Size(38, 34),
              padding: EdgeInsets.zero,
            ),
          ),
        ],
      ),
    );
  }
}
