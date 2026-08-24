import 'dart:async';

import 'package:flutter/services.dart';

abstract interface class CastPlatform {
  Stream<Map<Object?, Object?>> get snapshots;

  Future<Map<Object?, Object?>?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]);
}

class MethodChannelCastPlatform implements CastPlatform {
  const MethodChannelCastPlatform({
    MethodChannel methodChannel = const MethodChannel(_methodChannelName),
    EventChannel eventChannel = const EventChannel(_eventChannelName),
  }) : _methodChannel = methodChannel,
       _eventChannel = eventChannel;

  static const String _methodChannelName = 'com.app0122.maimai.app/cast';
  static const String _eventChannelName = 'com.app0122.maimai.app/cast_events';

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  @override
  Stream<Map<Object?, Object?>> get snapshots => _eventChannel
      .receiveBroadcastStream()
      .where((dynamic event) => event is Map)
      .map((dynamic event) => Map<Object?, Object?>.from(event as Map));

  @override
  Future<Map<Object?, Object?>?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    final dynamic result = await _methodChannel.invokeMethod<dynamic>(
      method,
      arguments,
    );
    return result is Map ? Map<Object?, Object?>.from(result) : null;
  }
}
