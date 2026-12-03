import 'library_models.dart';

/// 歌词搜索参数：歌曲名 + 歌手。
///
/// 自动查询优先使用服务器返回的元数据（`Song.title` / `Song.artist`），
/// 但很多文件的内嵌标签带音轨号或扩展名（`01 - 晴天.mp3`），直接拿去
/// 搜索会查不到。这里统一做一次「可读标题」清洗；手动搜索也会存成
/// [LyricQuery]，下次加载同一首歌时优先使用。
class LyricQuery {
  const LyricQuery({required this.title, this.artist = ''});

  final String title;
  final String artist;

  bool get isValid => title.trim().isNotEmpty;

  /// 去掉扩展名、开头的音轨号，并把连续空白压成一个空格。
  static String cleanTitle(String raw) {
    var value = raw.trim();
    value = value.replaceFirst(
      RegExp(
        r'\.(mp3|flac|m4a|m4b|aac|wav|wave|ogg|oga|opus|wma|ape|dsf|dff|tta|wv|mp4|webm)$',
        caseSensitive: false,
      ),
      '',
    );
    // 处理「01 - 歌名」「1-01 歌名」这类音轨号，最多去掉两层。
    final trackNo = RegExp(r'^\s*\[?\d{1,3}\]?\s*[\s._-]+\s*');
    for (var i = 0; i < 2; i++) {
      value = value.replaceFirst(trackNo, '');
    }
    return value.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// 从歌曲元数据构造默认查询；清洗后为空时退回文件名。
  factory LyricQuery.fromSong(Song song) {
    var title = cleanTitle(song.title);
    if (title.isEmpty || title == '未知歌曲' || title == '未知标题') {
      final path = song.path ?? '';
      final name = path.split(RegExp(r'[/\\]')).last;
      title = cleanTitle(name);
    }
    var artist = (song.artist ?? '').trim();
    if (artist == '未知歌手' || artist == '未知艺术家') artist = '';
    return LyricQuery(title: title, artist: artist);
  }

  LyricQuery copyWith({String? title, String? artist}) =>
      LyricQuery(title: title ?? this.title, artist: artist ?? this.artist);

  Map<String, dynamic> toJson() => {'title': title, 'artist': artist};

  static LyricQuery? fromJson(Map<String, dynamic> json) {
    final title = (json['title'] as String?)?.trim() ?? '';
    if (title.isEmpty) return null;
    return LyricQuery(
      title: title,
      artist: (json['artist'] as String?)?.trim() ?? '',
    );
  }
}
