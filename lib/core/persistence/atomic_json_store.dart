import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Serializes operations in this isolate and replaces files only after flushing.
/// The previous valid document remains available if the primary is corrupted.
class AtomicJsonStore {
  AtomicJsonStore(this.fileProvider);

  final Future<File> Function() fileProvider;
  Future<void> _pending = Future<void>.value();
  static final Map<String, Future<void>> _fileOperations = {};

  Future<T> _run<T>(Future<T> Function(File file) operation) {
    final result = _pending.then((_) async {
      final file = await fileProvider();
      final key = file.absolute.path;
      final previous = _fileOperations[key] ?? Future<void>.value();
      final result = previous.then((_) => operation(file));
      final settled = result.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      _fileOperations[key] = settled;
      unawaited(
        settled.then((_) {
          if (identical(_fileOperations[key], settled)) {
            _fileOperations.remove(key);
          }
        }),
      );
      return result;
    });
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<Map<String, Object?>?> read() => _run((file) async {
    return await _readMap(file) ?? await _readMap(File('${file.path}.bak'));
  });

  Future<void> write(Map<String, Object?> value) {
    // Capture caller-owned collections before waiting for earlier operations.
    final encoded = jsonEncode(value);
    return _run((file) async {
      await file.parent.create(recursive: true);
      final previous = await _readMap(file);
      if (previous != null) {
        await _replace(File('${file.path}.bak'), jsonEncode(previous));
      }
      await _replace(file, encoded);
    });
  }

  Future<void> clear() => _run((file) async {
    await file.parent.create(recursive: true);
    // A committed empty document prevents resurrection if clearing is interrupted.
    await _replace(file, '{}');
    final backup = File('${file.path}.bak');
    if (await backup.exists()) await backup.delete();
    await file.delete();
  });

  static Future<Map<String, Object?>?> _readMap(File file) async {
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static Future<void> _replace(File file, String contents) async {
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(contents, flush: true);
    await temporary.rename(file.path);
  }
}
