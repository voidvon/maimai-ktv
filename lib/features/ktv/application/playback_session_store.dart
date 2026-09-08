import 'dart:io';

import 'package:flutter/services.dart';
import 'package:ktv2/ktv2.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../core/models/song.dart';
import '../../../core/persistence/atomic_json_store.dart';

typedef PlaybackSessionFileProvider = Future<File> Function();

class PersistedPlaybackSession {
  const PersistedPlaybackSession({
    required this.queuedSongs,
    required this.playbackProgress,
    required this.wasPlaying,
    required this.audioOutputMode,
  });

  final List<Song> queuedSongs;
  final double playbackProgress;
  final bool wasPlaying;
  final AudioOutputMode audioOutputMode;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'queuedSongs': queuedSongs.map(_songToJson).toList(growable: false),
      'playbackProgress': playbackProgress,
      'wasPlaying': wasPlaying,
      'audioOutputMode': audioOutputMode.name,
    };
  }

  static PersistedPlaybackSession? fromJson(Map<Object?, Object?> json) {
    final Object? songsObject = json['queuedSongs'];
    final Object? progressObject = json['playbackProgress'];
    final Object? playingObject = json['wasPlaying'];
    final Object? audioModeObject = json['audioOutputMode'];
    if (songsObject is! List ||
        progressObject is! num ||
        playingObject is! bool ||
        audioModeObject is! String) {
      return null;
    }

    final List<Song> queuedSongs = songsObject
        .whereType<Map>()
        .map(
          (Map<Object?, Object?> item) => _songFromJson(
            item.map(
              (Object? key, Object? value) => MapEntry(key.toString(), value),
            ),
          ),
        )
        .whereType<Song>()
        .toList(growable: false);

    return PersistedPlaybackSession(
      queuedSongs: queuedSongs,
      playbackProgress: progressObject.toDouble().clamp(0.0, 1.0),
      wasPlaying: playingObject,
      audioOutputMode: AudioOutputMode.values.firstWhere(
        (AudioOutputMode mode) => mode.name == audioModeObject,
        orElse: () => AudioOutputMode.original,
      ),
    );
  }

  static Map<String, Object?> _songToJson(Song song) {
    return <String, Object?>{
      'songId': song.songId,
      'sourceId': song.sourceId,
      'sourceSongId': song.sourceSongId,
      'title': song.title,
      'artist': song.artist,
      'languages': song.languages,
      'tags': song.tags,
      'searchIndex': song.searchIndex,
      'mediaPath': song.mediaPath,
    };
  }

  static Song? _songFromJson(Map<String, Object?> json) {
    final Object? songId = json['songId'];
    final Object? sourceId = json['sourceId'];
    final Object? sourceSongId = json['sourceSongId'];
    final Object? title = json['title'];
    final Object? artist = json['artist'];
    final Object? searchIndex = json['searchIndex'];
    final Object? mediaPath = json['mediaPath'];
    final Object? languagesObject = json['languages'];
    final Object? tagsObject = json['tags'];
    if (songId is! String ||
        sourceId is! String ||
        sourceSongId is! String ||
        title is! String ||
        artist is! String ||
        searchIndex is! String ||
        mediaPath is! String ||
        languagesObject is! List) {
      return null;
    }

    final List<String> languages = languagesObject.whereType<String>().toList(
      growable: false,
    );
    final List<String> tags = tagsObject is List
        ? tagsObject.whereType<String>().toList(growable: false)
        : const <String>[];
    return Song(
      songId: songId,
      sourceId: sourceId,
      sourceSongId: sourceSongId,
      title: title,
      artist: artist,
      languages: languages,
      tags: tags,
      searchIndex: searchIndex,
      mediaPath: mediaPath,
    );
  }
}

class PlaybackSessionStore {
  PlaybackSessionStore({PlaybackSessionFileProvider? fileProvider})
    : _fileProvider = fileProvider ?? _createDefaultFileProvider();

  final PlaybackSessionFileProvider _fileProvider;
  late final AtomicJsonStore _store = AtomicJsonStore(_fileProvider);
  static int _fallbackFileSeed = 0;

  Future<PersistedPlaybackSession?> loadSession() async {
    final decoded = await _store.read();
    if (decoded == null) return null;
    final Object? sessionObject = decoded['session'];
    if (sessionObject is! Map) {
      return null;
    }
    return PersistedPlaybackSession.fromJson(sessionObject);
  }

  Future<void> saveSession(PersistedPlaybackSession session) {
    return _store.write({'version': 1, 'session': session.toJson()});
  }

  Future<void> clearSession() => _store.clear();

  static PlaybackSessionFileProvider _createDefaultFileProvider() {
    File? resolvedFile;
    return () async {
      if (resolvedFile != null) {
        return resolvedFile!;
      }

      Directory supportDirectory;
      String fileName = 'playback_session.json';
      try {
        supportDirectory = await getApplicationSupportDirectory();
      } on MissingPluginException {
        supportDirectory = Directory.systemTemp;
        _fallbackFileSeed += 1;
        fileName =
            'playback_session_test_${DateTime.now().microsecondsSinceEpoch}_$_fallbackFileSeed.json';
      }

      final Directory storeDirectory = Directory(
        path.join(supportDirectory.path, 'ktv'),
      );
      if (!await storeDirectory.exists()) {
        await storeDirectory.create(recursive: true);
      }
      resolvedFile = File(path.join(storeDirectory.path, fileName));
      return resolvedFile!;
    };
  }
}
