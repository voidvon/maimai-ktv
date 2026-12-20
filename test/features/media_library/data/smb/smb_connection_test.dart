import 'dart:async';
import 'dart:typed_data';

import 'package:dart_smb2/dart_smb2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maimai_ktv/features/media_library/data/smb/smb_connection.dart';
import 'package:maimai_ktv/features/media_library/data/smb/smb_models.dart';

void main() {
  test(
    'openRead validates offset and traversal path eagerly without opening handle',
    () async {
      final _FakeSmb2Pool pool = _FakeSmb2Pool();
      final DartSmb2Connection connection = DartSmb2Connection(pool);

      await expectLater(
        connection.openRead('/KTV/song.mp4', start: -1),
        throwsA(isA<SmbException>()),
      );
      await expectLater(
        connection.openRead('/KTV/../secret.mp4'),
        throwsA(isA<SmbException>()),
      );
      expect(pool.openCount, 0);
      expect(pool.closeCount, 0);
    },
  );

  test(
    'openRead opens handle lazily on subscription and closes on completion',
    () async {
      final _FakeSmb2Pool pool = _FakeSmb2Pool(
        fileBytes: Uint8List.fromList('abcdef'.codeUnits),
      );
      final DartSmb2Connection connection = DartSmb2Connection(pool);

      final Stream<Uint8List> stream = await connection.openRead(
        '/KTV/song.mp4',
        start: 2,
      );
      expect(pool.openCount, 0);

      final List<Uint8List> chunks = await stream.toList();

      expect(pool.openCount, 1);
      expect(pool.lastOpenedPath, 'KTV/song.mp4');
      expect(pool.closeCount, 1);
      expect(
        String.fromCharCodes(chunks.expand((Uint8List chunk) => chunk)),
        'cdef',
      );
    },
  );

  test('openRead closes handle when start is at or beyond EOF', () async {
    final _FakeSmb2Pool pool = _FakeSmb2Pool(
      fileBytes: Uint8List.fromList('abc'.codeUnits),
    );
    final DartSmb2Connection connection = DartSmb2Connection(pool);

    final Stream<Uint8List> stream = await connection.openRead(
      '/KTV/song.mp4',
      start: 3,
    );
    final List<Uint8List> chunks = await stream.toList();

    expect(chunks, isEmpty);
    expect(pool.openCount, 1);
    expect(pool.closeCount, 1);
  });

  test(
    'openRead closes handle when subscription is cancelled mid-stream',
    () async {
      final _FakeSmb2Pool pool = _FakeSmb2Pool(
        fileBytes: Uint8List(2 * 1024 * 1024),
      );
      final DartSmb2Connection connection = DartSmb2Connection(pool);

      final Stream<Uint8List> stream = await connection.openRead(
        '/KTV/large.mp4',
      );
      final Completer<void> firstChunkSeen = Completer<void>();
      late final StreamSubscription<Uint8List> subscription;
      subscription = stream.listen((Uint8List _) {
        if (!firstChunkSeen.isCompleted) {
          firstChunkSeen.complete();
        }
      });

      await firstChunkSeen.future;
      await subscription.cancel();

      expect(pool.openCount, 1);
      expect(pool.closeCount, 1);
    },
  );

  test('stat translates timeout into SmbException', () async {
    final _FakeSmb2Pool pool = _FakeSmb2Pool(
      statCompleter: Completer<Smb2Stat>(),
    );
    final DartSmb2Connection connection = DartSmb2Connection(
      pool,
      timeout: const Duration(milliseconds: 20),
    );

    await expectLater(
      connection.stat('/KTV/song.mp4'),
      throwsA(
        isA<SmbException>().having(
          (SmbException error) => error.cause,
          'cause',
          isA<TimeoutException>(),
        ),
      ),
    );
  });

  test('listDirectory translates timeout into SmbException', () async {
    final _FakeSmb2Pool pool = _FakeSmb2Pool(
      listCompleter: Completer<List<Smb2DirEntry>>(),
    );
    final DartSmb2Connection connection = DartSmb2Connection(
      pool,
      timeout: const Duration(milliseconds: 20),
    );

    await expectLater(
      connection.listDirectory('/KTV'),
      throwsA(
        isA<SmbException>().having(
          (SmbException error) => error.cause,
          'cause',
          isA<TimeoutException>(),
        ),
      ),
    );
  });

  test(
    'openRead translates openFileWithSize timeout into SmbException',
    () async {
      final _FakeSmb2Pool pool = _FakeSmb2Pool(
        openCompleter: Completer<(Smb2PoolHandle, int)>(),
      );
      final DartSmb2Connection connection = DartSmb2Connection(
        pool,
        timeout: const Duration(milliseconds: 20),
      );

      final Stream<Uint8List> stream = await connection.openRead(
        '/KTV/song.mp4',
      );

      await expectLater(
        stream.toList(),
        throwsA(
          isA<SmbException>().having(
            (SmbException error) => error.cause,
            'cause',
            isA<TimeoutException>(),
          ),
        ),
      );
      expect(pool.closeCount, 0);
    },
  );

  test(
    'openRead translates readFromHandle timeout into SmbException and closes handle',
    () async {
      final _FakeSmb2Pool pool = _FakeSmb2Pool(
        fileBytes: Uint8List.fromList('abcdef'.codeUnits),
        readCompleter: Completer<Uint8List>(),
      );
      final DartSmb2Connection connection = DartSmb2Connection(
        pool,
        timeout: const Duration(milliseconds: 20),
      );

      final Stream<Uint8List> stream = await connection.openRead(
        '/KTV/song.mp4',
      );

      await expectLater(
        stream.toList(),
        throwsA(
          isA<SmbException>().having(
            (SmbException error) => error.cause,
            'cause',
            isA<TimeoutException>(),
          ),
        ),
      );
      expect(pool.openCount, 1);
      expect(pool.closeCount, 1);
    },
  );
}

class _FakeSmb2Pool implements Smb2Pool {
  _FakeSmb2Pool({
    Uint8List? fileBytes,
    this.statCompleter,
    this.listCompleter,
    this.openCompleter,
    this.readCompleter,
  }) : _fileBytes = fileBytes ?? Uint8List(0);

  final Uint8List _fileBytes;
  final Completer<Smb2Stat>? statCompleter;
  final Completer<List<Smb2DirEntry>>? listCompleter;
  final Completer<(Smb2PoolHandle, int)>? openCompleter;
  final Completer<Uint8List>? readCompleter;

  int openCount = 0;
  int closeCount = 0;
  String? lastOpenedPath;

  @override
  Future<Smb2Stat> stat(String path) {
    final Completer<Smb2Stat>? completer = statCompleter;
    if (completer != null) {
      return completer.future;
    }
    final DateTime now = DateTime.fromMillisecondsSinceEpoch(1000);
    return Future<Smb2Stat>.value(
      Smb2Stat(
        type: Smb2FileType.file,
        size: _fileBytes.length,
        modified: now,
        created: now,
      ),
    );
  }

  @override
  Future<List<Smb2DirEntry>> listDirectory(String path) {
    final Completer<List<Smb2DirEntry>>? completer = listCompleter;
    if (completer != null) {
      return completer.future;
    }
    return Future<List<Smb2DirEntry>>.value(const <Smb2DirEntry>[]);
  }

  @override
  Future<(Smb2PoolHandle, int)> openFileWithSize(String path) {
    openCount += 1;
    lastOpenedPath = path;
    final Completer<(Smb2PoolHandle, int)>? completer = openCompleter;
    if (completer != null) {
      return completer.future;
    }
    return Future<(Smb2PoolHandle, int)>.value((
      _FakeSmb2PoolHandle(path),
      _fileBytes.length,
    ));
  }

  @override
  Future<Uint8List> readFromHandle(
    Smb2PoolHandle handle, {
    int offset = 0,
    required int length,
  }) {
    final Completer<Uint8List>? completer = readCompleter;
    if (completer != null) {
      return completer.future;
    }
    final int end = (offset + length).clamp(0, _fileBytes.length);
    return Future<Uint8List>.value(
      Uint8List.sublistView(_fileBytes, offset, end),
    );
  }

  @override
  Future<void> closeHandle(Smb2PoolHandle handle) async {
    closeCount += 1;
  }

  @override
  Future<void> disconnect() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSmb2PoolHandle implements Smb2PoolHandle {
  _FakeSmb2PoolHandle(this.path);

  @override
  final String path;

  @override
  bool closed = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
