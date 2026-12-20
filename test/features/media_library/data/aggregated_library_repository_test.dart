import 'dart:async';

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

  test(
    'refresh runs available sources concurrently and preserves source order for failures',
    () async {
      final calls = <String>[];
      final localStarted = Completer<void>();
      final webdavStarted = Completer<void>();
      final localGate = Completer<void>();
      final webdavGate = Completer<void>();
      final smbGate = Completer<void>();
      final repository = DefaultAggregatedLibraryRepository(
        sources: [
          _Source(
            'local',
            calls,
            onRefresh: () async {
              localStarted.complete();
              await localGate.future;
              throw StateError('local failed last');
            },
          ),
          _Source(
            'webdav',
            calls,
            onRefresh: () async {
              webdavStarted.complete();
              await webdavGate.future;
              throw StateError('webdav failed first');
            },
          ),
          _Source(
            'smb',
            calls,
            onRefresh: () async {
              await smbGate.future;
            },
          ),
        ],
      );

      final Future<void> refreshFuture = repository.refreshSources(
        localDirectory: '/music',
      );
      await Future.wait(<Future<void>>[
        localStarted.future,
        webdavStarted.future,
      ]);
      expect(calls, ['local', 'webdav', 'smb']);

      // Complete webdav before local to prove failure order follows _sources.
      webdavGate.complete();
      smbGate.complete();
      await Future<void>.delayed(Duration.zero);
      localGate.complete();

      await expectLater(
        refreshFuture,
        throwsA(
          isA<SourceRefreshException>().having(
            (error) => error.failures.keys.toList(),
            'ordered failed sources',
            ['local', 'webdav'],
          ),
        ),
      );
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
    this.onRefresh,
  });
  @override
  final String sourceId;
  final List<String> calls;
  final bool fails;
  final bool available;
  final Future<void> Function()? onRefresh;

  @override
  bool isAvailable({String? localDirectory}) => available;

  @override
  Future<void> refresh({String? localDirectory}) async {
    calls.add(sourceId);
    if (onRefresh != null) {
      await onRefresh!();
      return;
    }
    if (fails) throw StateError('$sourceId offline');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
