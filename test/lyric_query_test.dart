import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yinghua/data/local/settings_store.dart';
import 'package:yinghua/data/models/library_models.dart';
import 'package:yinghua/data/models/lyric_query.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cleanTitle removes extension and leading track numbers', () {
    expect(LyricQuery.cleanTitle('01 - 晴天.mp3'), '晴天');
    expect(LyricQuery.cleanTitle('12. 七里香.FLAC'), '七里香');
    expect(LyricQuery.cleanTitle('1-01 夜曲'), '夜曲');
    expect(LyricQuery.cleanTitle('[03] 稻香'), '稻香');
    expect(LyricQuery.cleanTitle('2002年的第一场雪'), '2002年的第一场雪');
    expect(LyricQuery.cleanTitle('24K Magic'), '24K Magic');
    expect(LyricQuery.cleanTitle('  富士山下  '), '富士山下');
  });

  test('LyricQuery.fromSong prefers metadata and falls back to path', () {
    const song = Song(
      id: '1',
      title: '03 - 富士山下.mp3',
      artist: '陈奕迅',
      path: '/music/陈奕迅/03 - 富士山下.mp3',
    );
    final query = LyricQuery.fromSong(song);
    expect(query.title, '富士山下');
    expect(query.artist, '陈奕迅');

    const noTitle = Song(
      id: '2',
      title: '未知歌曲',
      artist: '未知歌手',
      path: '/music/陈奕迅/富士山下.flac',
    );
    final fallback = LyricQuery.fromSong(noTitle);
    expect(fallback.title, '富士山下');
    expect(fallback.artist, '');
  });

  test('SettingsStore persists manual lyric queries', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsStore();
    await settings.init();

    expect(settings.lyricQueryFor('song-1'), isNull);

    await settings.setLyricQuery(
      'song-1',
      const LyricQuery(title: '富士山下', artist: '陈奕迅'),
    );
    expect(settings.lyricQueryFor('song-1')!.artist, '陈奕迅');

    final restored = SettingsStore();
    await restored.init();
    expect(restored.lyricQueryFor('song-1')!.title, '富士山下');

    await restored.clearLyricQuery('song-1');
    expect(restored.lyricQueryFor('song-1'), isNull);
  });
}
