import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../core/persistence/atomic_json_store.dart';
import 'download_manager_models.dart';

typedef DownloadTaskFileProvider = Future<File> Function();

class DownloadTaskStore {
  DownloadTaskStore({DownloadTaskFileProvider? fileProvider})
    : _fileProvider = fileProvider ?? _defaultFileProvider;

  final DownloadTaskFileProvider _fileProvider;
  late final AtomicJsonStore _store = AtomicJsonStore(_fileProvider);

  Future<List<DownloadingSongItem>> loadTasks() async {
    final decoded = await _store.read();
    if (decoded == null) return const <DownloadingSongItem>[];
    final Object? tasksObject = decoded['tasks'];
    if (tasksObject is! List) {
      return const <DownloadingSongItem>[];
    }

    return tasksObject
        .whereType<Map>()
        .map(
          (Map<Object?, Object?> item) => DownloadingSongItem.fromJson(
            item.map(
              (Object? key, Object? value) => MapEntry(key.toString(), value),
            ),
          ),
        )
        .where(
          (DownloadingSongItem item) =>
              item.songId.trim().isNotEmpty &&
              item.sourceId.trim().isNotEmpty &&
              item.sourceSongId.trim().isNotEmpty,
        )
        .toList(growable: false);
  }

  Future<void> saveTasks(List<DownloadingSongItem> tasks) {
    return _store.write({
      'version': 1,
      'tasks': tasks.map((item) => item.toJson()).toList(),
    });
  }

  static Future<File> _defaultFileProvider() async {
    final Directory supportDirectory = await getApplicationSupportDirectory();
    final Directory storeDirectory = Directory(
      path.join(supportDirectory.path, 'ktv'),
    );
    if (!await storeDirectory.exists()) {
      await storeDirectory.create(recursive: true);
    }
    return File(path.join(storeDirectory.path, 'download_tasks.json'));
  }
}
