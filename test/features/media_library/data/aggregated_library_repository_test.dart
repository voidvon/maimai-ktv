import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/media_library/data/aggregated_library_repository.dart';

void main() {
  test(
    'refresh continues after a source fails and reports every failed source',
    () async {
      final calls = <String>[];
      final repository = DefaultAggregatedLibraryRepository(
        sources: [
          _Source('local', calls),
          _Source('webdav', calls, fails: true),
          _Source('smb', calls),
          _Source('baidu_pan', calls, fails: true),
        ],
      );
      await expectLater(
        repository.refreshSources(localDirectory: '/music'),
        throwsA(
          isA<SourceRefreshException>().having(
            (error) => error.failures.keys,
            'failed sources',
            ['webdav', 'baidu_pan'],
          ),
        ),
      );
      expect(calls, ['local', 'webdav', 'smb', 'baidu_pan']);
    },
  );

  test('successful refresh skips unavailable sources', () async {
    final calls = <String>[];
    final repository = DefaultAggregatedLibraryRepository(
      sources: [
        _Source('local', calls, available: false),
        _Source('smb', calls),
      ],
    );
    await repository.refreshSources();
    expect(calls, ['smb']);
  });
}

class _Source implements AggregatedSongSource {
  _Source(
    this.sourceId,
    this.calls, {
    this.fails = false,
    this.available = true,
  });
  @override
  final String sourceId;
  final List<String> calls;
  final bool fails;
  final bool available;

  @override
  bool isAvailable({String? localDirectory}) => available;

  @override
  Future<void> refresh({String? localDirectory}) async {
    calls.add(sourceId);
    if (fails) throw StateError('$sourceId offline');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
