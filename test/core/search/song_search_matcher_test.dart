import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/core/models/song.dart';
import 'package:maimai_ktv/core/search/song_search_matcher.dart';

void main() {
  final Song song = Song(
    songId: 'song-1',
    sourceId: 'local',
    sourceSongId: 'source-song-1',
    title: '中文歌曲 Hello',
    artist: '周杰伦',
    languages: const <String>['国语'],
    searchIndex: '中文歌曲 hello 周杰伦 国语',
    mediaPath: '/music/song-1.mp4',
  );

  test('matches Chinese title and artist by consecutive pinyin initials', () {
    expect(matchesSongSearch(song, 'zw'), isTrue);
    expect(matchesSongSearch(song, 'ZJL'), isTrue);
  });

  test('preserves exact Chinese and case-insensitive text search', () {
    expect(matchesSongSearch(song, '中文'), isTrue);
    expect(matchesSongSearch(song, 'HELLO'), isTrue);
  });

  test('does not enable full-pinyin search', () {
    expect(matchesSongSearch(song, 'zhongwen'), isFalse);
    expect(matchesSongSearch(song, 'zhoujielun'), isFalse);
  });

  test('matches any supported reading of a polyphonic character', () {
    expect(matchesPinyinInitials('重庆', 'cq'), isTrue);
    expect(matchesPinyinInitials('重庆', 'zq'), isTrue);
  });

  test('requires initials to map to consecutive characters', () {
    expect(matchesPinyinInitials('中间文本', 'zw'), isFalse);
  });

  test('isPinyinInitialsQuery accepts only ASCII letters', () {
    expect(isPinyinInitialsQuery('zw'), isTrue);
    expect(isPinyinInitialsQuery(' ZJL '), isTrue);
    expect(isPinyinInitialsQuery(''), isFalse);
    expect(isPinyinInitialsQuery('中文'), isFalse);
    expect(isPinyinInitialsQuery('a_b'), isFalse);
    expect(isPinyinInitialsQuery('100%'), isFalse);
    expect(isPinyinInitialsQuery('a b'), isFalse);
  });

  test('buildPinyinInitialsIndex matches initials semantics', () {
    expect(buildPinyinInitialsIndex('中文 歌曲'), 'zwgq');
    expect(buildPinyinInitialsIndex('中文歌曲 Hello'), 'zwgqhello');
    final Set<String> chongqing = buildPinyinInitialsIndex(
      '重庆',
    ).split(' ').toSet();
    expect(chongqing, containsAll(<String>['cq', 'zq']));
    expect(buildPinyinInitialsIndex('A-Lin'), 'a lin');
    expect(buildPinyinInitialsIndex('100%_测试'), 'cs');
    expect(buildPinyinInitialsIndex('123 - !@#'), '');
  });

  test('buildPinyinInitialsIndex emits overflow marker above maxVariants', () {
    final String overflowed = buildPinyinInitialsIndex('重重重重重重');
    expect(overflowed, contains(pinyinInitialsOverflowMarker));
    expect(matchesPinyinInitials('重重重重重重', 'zczczc'), isTrue);
    expect(matchesPinyinInitials('重重重重重重', 'xxxxxx'), isFalse);
  });

  test(
    'buildPinyinInitialsIndex stays consistent with matchesPinyinInitials',
    () {
      const List<String> texts = <String>[
        '中文歌曲 Hello',
        '重庆森林',
        'A-Lin - 给我一个理由忘记',
        '周杰伦 & 张学友',
        '100%_测试',
      ];
      const List<String> queries = <String>[
        'zw',
        'zwh',
        'qhe',
        'cq',
        'zq',
        'al',
        'lin',
        'zjl',
        'zxy',
        'lz',
        'cs',
        'zhongwen',
      ];
      for (final String text in texts) {
        final String index = buildPinyinInitialsIndex(text);
        for (final String query in queries) {
          final bool expected = matchesPinyinInitials(text, query);
          final bool indexedMatch = index.contains(pinyinInitialsOverflowMarker)
              ? expected
              : index.contains(query);
          expect(
            indexedMatch,
            expected,
            reason: 'text="$text" query="$query" index="$index"',
          );
        }
      }
    },
  );
}
