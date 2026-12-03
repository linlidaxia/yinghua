import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../../data/local/settings_store.dart';
import '../../data/models/library_models.dart';
import '../../data/models/lyric_query.dart';
import '../../playback/playback_controller.dart';
import '../widgets/common.dart';

/// 手动搜索歌词：把发给歌词接口的歌名 / 歌手弹出来，允许用户修改后重查。
Future<void> showManualLyricSheet(BuildContext context, Song song) async {
  await showAppSheet<void>(context, (_) => _ManualLyricBody(song: song));
}

class _ManualLyricBody extends StatefulWidget {
  const _ManualLyricBody({required this.song});

  final Song song;

  @override
  State<_ManualLyricBody> createState() => _ManualLyricBodyState();
}

class _ManualLyricBodyState extends State<_ManualLyricBody> {
  late final PlaybackController _playback = context.read<PlaybackController>();
  late final SettingsStore _settings = context.read<SettingsStore>();
  late final LyricQuery _initial =
      _settings.lyricQueryFor(widget.song.id) ??
      LyricQuery.fromSong(widget.song);
  late final TextEditingController _title = TextEditingController(
    text: _initial.title,
  );
  late final TextEditingController _artist = TextEditingController(
    text: _initial.artist,
  );
  bool _searching = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '歌曲名不能为空');
      return;
    }
    setState(() {
      _searching = true;
      _error = null;
    });
    final ok = await _playback.searchLyricsManually(title, _artist.text.trim());
    if (!mounted) return;
    if (ok) {
      showToast(context, '已找到歌词，下次会优先使用这组参数');
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _searching = false;
      _error = _playback.lyricError ?? '没有找到歌词，试试简化歌名或去掉括号内容';
    });
  }

  Future<void> _reset() async {
    setState(() => _searching = true);
    await _playback.clearManualLyricQuery();
    if (!mounted) return;
    showToast(context, '已恢复自动匹配歌词');
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final hasManual = _settings.lyricQueryFor(widget.song.id) != null;
    final path = widget.song.path ?? '';
    final fileName = path.split(RegExp(r'[/\\]')).last;

    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
      children: [
        Text('手动搜索歌词', style: AppText.h2.copyWith(color: palette.textPrimary)),
        const SizedBox(height: 6),
        Text(
          '自动匹配会使用服务器读取到的歌曲信息。如果歌名带音轨号、扩展名，'
          '或歌手标签不准确，可以在这里改成你要搜索的关键词。',
          style: AppText.caption.copyWith(
            color: palette.textTertiary,
            height: 1.6,
          ),
        ),
        const SizedBox(height: 16),
        _Field(label: '歌曲名', hint: '例如：晴天', controller: _title),
        const SizedBox(height: 8),
        Text(
          '当前文件：${fileName.isEmpty ? '未知' : fileName}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.caption.copyWith(color: palette.textTertiary),
        ),
        const SizedBox(height: 14),
        _Field(label: '歌手', hint: '可选，留空则只按歌名搜索', controller: _artist),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            style: AppText.caption.copyWith(
              color: const Color(0xFFD13B3B),
              height: 1.5,
            ),
          ),
        ],
        const SizedBox(height: 20),
        Row(
          children: [
            if (hasManual) ...[
              Expanded(
                child: GhostButton(
                  label: '恢复自动',
                  icon: Icons.restart_alt_rounded,
                  onPressed: _searching ? null : _reset,
                ),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              flex: 2,
              child: BrandButton(
                label: _searching ? '搜索中…' : '搜索歌词',
                onPressed: _searching ? null : _search,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          '搜索使用 LRCLIB 与已配置的自定义歌词接口；找到后会优先使用这组参数。',
          style: AppText.caption.copyWith(
            color: palette.textTertiary,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.label,
    required this.hint,
    required this.controller,
  });

  final String label;
  final String hint;
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return Row(
      children: [
        SizedBox(
          width: 54,
          child: Text(
            label,
            style: AppText.bodySm.copyWith(color: palette.textPrimary),
          ),
        ),
        Expanded(
          child: TextField(
            controller: controller,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(hintText: hint),
          ),
        ),
      ],
    );
  }
}
