import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ktv2/ktv2.dart';
import 'package:maimai_ktv/features/ktv/application/playback_session_store.dart';
import 'package:maimai_ktv/features/ktv/application/download_task_store.dart';
import 'package:maimai_ktv/features/ktv/application/download_manager_models.dart';

void main() {
  late Directory directory;
  setUp(
    () async =>
        directory = await Directory.systemTemp.createTemp('ktv-session-'),
  );
  tearDown(() => directory.delete(recursive: true));

  final task = DownloadingSongItem(
    songId: 'pending',
    sourceId: 'webdav',
    sourceSongId: '/song.mp4',
    title: '待唱',
    artist: '歌手',
    startedAtMillis: 1,
    updatedAtMillis: 1,
  );
  PersistedPlaybackSession session() => PersistedPlaybackSession(
    queuedSongs: [task.toSong()],
    playbackProgress: 0.25,
    wasPlaying: false,
    audioOutputMode: AudioOutputMode.accompaniment,
  );

  test(
    'pending songs without language metadata survive disk round trip',
    () async {
      final file = File('${directory.path}/session.json');
      await PlaybackSessionStore(
        fileProvider: () async => file,
      ).saveSession(session());
      final restored = await PlaybackSessionStore(
        fileProvider: () async => file,
      ).loadSession();
      expect(restored!.queuedSongs.single.songId, 'pending');
      expect(restored.playbackProgress, 0.25);
      expect(restored.audioOutputMode, AudioOutputMode.accompaniment);
      expect(restored.wasPlaying, isFalse);
    },
  );

  test('malformed song fields do not discard other queued songs', () {
    final json = session().toJson();
    json['queuedSongs'] = [
      {'songId': 42},
      ...json['queuedSongs'] as List,
    ];
    expect(
      PersistedPlaybackSession.fromJson(json)!.queuedSongs.single.songId,
      'pending',
    );
  });

  test(
    'download task backup restores tasks after interrupted legacy write',
    () async {
      final file = File('${directory.path}/tasks.json');
      final store = DownloadTaskStore(fileProvider: () async => file);
      await store.saveTasks([task]);
      await store.saveTasks([task.copyWith(progress: 0.5)]);
      await file.writeAsString('{');
      final restored = await DownloadTaskStore(
        fileProvider: () async => file,
      ).loadTasks();
      expect(restored.single.sourceSongId, '/song.mp4');
      expect(restored.single.progress, 0);
    },
  );
}
