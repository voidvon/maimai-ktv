import Cocoa
import FlutterMacOS
import VLCKit

public final class Ktv2Plugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let bridge = NativeKtvPlayerBridge(messenger: registrar.messenger)
    let factory = NativeVideoViewFactory(bridge: bridge)
    registrar.register(factory, withId: "ktv/native_video_view")
  }
}

private final class NativeVideoViewFactory: NSObject, FlutterPlatformViewFactory {
  private let bridge: NativeKtvPlayerBridge

  init(bridge: NativeKtvPlayerBridge) {
    self.bridge = bridge
    super.init()
  }

  func create(
    withViewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> NSView {
    let view = NativeVideoView()
    bridge.attachVideoView(view)
    return view
  }
}

private final class NativeVideoView: NSView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.cgColor
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.cgColor
  }
}

private final class NativeKtvPlayerBridge: NSObject, FlutterStreamHandler, VLCMediaPlayerDelegate {
  private let vlcAudioChannelStereo = 1
  private let vlcAudioChannelLeft = 3
  private let vlcAudioChannelRight = 4

  private var player: VLCMediaPlayer
  private let methodChannel: FlutterMethodChannel
  private let eventChannel: FlutterEventChannel

  private weak var videoView: NSView?
  private var eventSink: FlutterEventSink?
  private var requestedAudioOutputMode = "original"
  private var pitchShiftSemitones = 0
  private var currentSingleTrackAudioOutputMode: String?
  private var isApplyingAudioOutputMode = false
  private var isReopeningPlayer = false
  private var isUserPaused = false
  private var currentSourceMediaPath: String?
  private var currentPlaybackMediaPath: String?
  private var playbackCompleted = false
  private var playbackError: String?
  private var lastKnownPositionMs = 0
  private var lastKnownDurationMs = 0
  private var pendingRestoreProgress: Float?
  private var pendingRestoreShouldResume: Bool?

  private func logAudioRouting(_ message: String) {
#if DEBUG
    NSLog("[KTV macOS] %@", message)
#endif
  }

  init(messenger: FlutterBinaryMessenger) {
    player = VLCMediaPlayer()
    methodChannel = FlutterMethodChannel(name: "ktv/native_player", binaryMessenger: messenger)
    eventChannel = FlutterEventChannel(name: "ktv/native_player_events", binaryMessenger: messenger)

    super.init()

    configurePlayer(player)
    eventChannel.setStreamHandler(self)
    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        if call.method == "dispose" {
          result(nil)
        } else {
          result(
            FlutterError(
              code: "PLAYER_DISPOSED",
              message: "Native player bridge has been released.",
              details: nil
            )
          )
        }
        return
      }
      self.handleMethodCall(call, result: result)
    }
  }

  deinit {
    eventSink = nil
    player.delegate = nil
    player.stop()
    player.media = nil
    player.drawable = nil
    methodChannel.setMethodCallHandler(nil)
  }

  private func configurePlayer(_ player: VLCMediaPlayer) {
    player.delegate = self
    player.drawable = videoView
    player.audioChannel = Int32(vlcAudioChannelStereo)
  }

  private func audioChannel(for mode: String) -> Int32 {
    mode == "accompaniment" ? Int32(vlcAudioChannelLeft) : Int32(vlcAudioChannelRight)
  }

  private func monoChannelLabel(for mode: String) -> String {
    mode == "accompaniment" ? "left" : "right"
  }

  private func resetSingleTrackRoutingToSourceIfNeeded() {
    guard let sourceMediaPath = currentSourceMediaPath else {
      return
    }
    let playbackPathUnchanged = currentPlaybackMediaPath == sourceMediaPath
    let playbackModeUnchanged = currentSingleTrackAudioOutputMode == requestedAudioOutputMode
    if playbackPathUnchanged && playbackModeUnchanged {
      return
    }
    let progress = currentPlaybackProgress
    let shouldResume = player.isPlaying
    reopenPlayer(
      with: sourceMediaPath,
      preserve: progress,
      shouldResume: shouldResume,
      singleTrackMode: requestedAudioOutputMode
    )
  }

  private func applySingleTrackAudioChannelRouting() {
    let targetChannel = audioChannel(for: requestedAudioOutputMode)
    let playbackPathUnchanged = currentPlaybackMediaPath == currentSourceMediaPath
    let playbackModeUnchanged = currentSingleTrackAudioOutputMode == requestedAudioOutputMode
    if playbackPathUnchanged && playbackModeUnchanged && player.audioChannel == targetChannel {
      return
    }

    resetSingleTrackRoutingToSourceIfNeeded()
    player.audioChannel = Int32(vlcAudioChannelStereo)
    player.audioChannel = targetChannel
    currentSingleTrackAudioOutputMode = requestedAudioOutputMode
    currentPlaybackMediaPath = currentSourceMediaPath
    playbackError = nil
    logAudioRouting(
      "single-track routed mode=\(requestedAudioOutputMode) channel=\(player.audioChannel)"
    )
  }

  private func media(for mediaPath: String, singleTrackMode: String?) -> VLCMedia {
    let media = VLCMedia(path: mediaPath)
    var audioFilters: [String] = []
    if let singleTrackMode {
      let modeValue = audioChannel(for: singleTrackMode)
      let monoChannel = monoChannelLabel(for: singleTrackMode)
      media.addOption(":stereo-mode=\(modeValue)")
      audioFilters.append("mono")
      media.addOption(":sout-mono-channel=\(monoChannel)")
      media.addOption(":sout-mono-downmix=false")
    }
    if pitchShiftSemitones != 0 {
      audioFilters.append("scaletempo_pitch")
      media.addOption(":pitch-shift=\(pitchShiftSemitones)")
    }
    if !audioFilters.isEmpty {
      media.addOption(":audio-filter=\(audioFilters.joined(separator: ","))")
    }
    return media
  }

  private func reopenPlayer(
    with mediaPath: String,
    preserve progress: Float,
    shouldResume: Bool,
    singleTrackMode: String?
  ) {
    // Reuse the existing VLCMediaPlayer instance. Rebuilding and immediately
    // stopping the previous player can race with VLCKit release callbacks on
    // macOS, which showed up as libvlc_media_player_destroy crashes.
    isReopeningPlayer = true
    isUserPaused = !shouldResume
    player.stop()
    player.media = nil
    player.audioChannel = Int32(vlcAudioChannelStereo)
    player.drawable = nil
    playbackCompleted = false
    playbackError = nil
    lastKnownPositionMs = 0
    lastKnownDurationMs = 0
    player.media = media(for: mediaPath, singleTrackMode: singleTrackMode)
    if let videoView {
      player.drawable = videoView
    }
    pendingRestoreProgress = progress > 0 ? progress : nil
    pendingRestoreShouldResume = shouldResume
    currentPlaybackMediaPath = mediaPath
    currentSingleTrackAudioOutputMode = singleTrackMode
    player.play()
    if let singleTrackMode {
      player.audioChannel = audioChannel(for: singleTrackMode)
    }
  }

  private var currentPlaybackProgress: Float {
    let durationMs = max(currentDurationMs, lastKnownDurationMs)
    let positionMs = max(currentPositionMs, lastKnownPositionMs)
    guard durationMs > 0 else {
      return min(max(player.position, 0), 1)
    }
    return min(max(Float(positionMs) / Float(durationMs), 0), 1)
  }

  func attachVideoView(_ view: NSView) {
    videoView = view
    player.drawable = view
    sendSnapshot()
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    events(currentSnapshot())
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  func mediaPlayerStateChanged(_ aNotification: Notification) {
    if Thread.isMainThread {
      handleMediaPlayerStateChanged()
    } else {
      DispatchQueue.main.async { [weak self] in
        self?.handleMediaPlayerStateChanged()
      }
    }
  }

  private func handleMediaPlayerStateChanged() {
    let newState = player.state
    switch newState {
    case .opening, .buffering:
      isReopeningPlayer = false
      playbackCompleted = false
      playbackError = nil
    case .playing:
      isReopeningPlayer = false
      if pendingRestoreShouldResume != false {
        isUserPaused = false
      }
      playbackCompleted = false
      playbackError = nil
    case .ended:
      playbackCompleted = currentSourceMediaPath != nil && !isReopeningPlayer
      playbackError = nil
    case .error:
      isReopeningPlayer = false
      playbackError = "macOS 原生播放器无法识别当前文件。"
    case .stopped:
      if currentSourceMediaPath != nil && !isReopeningPlayer && !isUserPaused && isNearMediaEnd {
        playbackCompleted = true
      }
    case .paused:
      break
    default:
      break
    }

    if !isReopeningPlayer {
      applyPendingPlaybackRestoreIfPossible()
      applyRequestedAudioOutputModeIfPossible()
    }
    sendSnapshot()
  }

  func mediaPlayerTimeChanged(_ aNotification: Notification) {
    if Thread.isMainThread {
      handleMediaPlayerTimeChanged()
    } else {
      DispatchQueue.main.async { [weak self] in
        self?.handleMediaPlayerTimeChanged()
      }
    }
  }

  private func handleMediaPlayerTimeChanged() {
    guard !isReopeningPlayer else {
      return
    }
    lastKnownPositionMs = currentPositionMs
    lastKnownDurationMs = currentDurationMs
    applyPendingPlaybackRestoreIfPossible()
    sendSnapshot()
  }

  private var isNearMediaEnd: Bool {
    let durationMs = max(currentDurationMs, lastKnownDurationMs)
    guard durationMs > 0 else {
      return false
    }
    let positionMs = max(currentPositionMs, lastKnownPositionMs)
    return positionMs >= max(durationMs - 1500, 0)
  }

  private func applyPendingPlaybackRestoreIfPossible() {
    guard let shouldResume = pendingRestoreShouldResume else {
      return
    }

    let progress = pendingRestoreProgress ?? 0
    if progress > 0 {
      let durationMs = max(currentDurationMs, lastKnownDurationMs)
      guard durationMs > 0 else {
        return
      }
      player.position = progress
      lastKnownPositionMs = Int(Float(durationMs) * progress)
    }

    if !shouldResume {
      isUserPaused = true
      player.pause()
    }
    pendingRestoreProgress = nil
    pendingRestoreShouldResume = nil
  }

  private var currentPositionMs: Int {
    Int(player.time.intValue)
  }

  private var currentDurationMs: Int {
    if let media = player.media {
      return Int(media.length.intValue)
    }
    return 0
  }

  private var availableAudioTracks: [(id: Int, name: String)] {
    let names = (player.audioTrackNames as? [String]) ?? []
    let indexes = (player.audioTrackIndexes as? [NSNumber]) ?? []
    let pairs = zip(indexes, names).compactMap { rawIndex, rawName -> (Int, String)? in
      let trackId = rawIndex.intValue
      if trackId < 0 {
        return nil
      }
      return (trackId, rawName)
    }
    return Array(pairs)
  }

  private var availableVideoTracks: [(id: Int, name: String)] {
    let names = (player.videoTrackNames as? [String]) ?? []
    let indexes = (player.videoTrackIndexes as? [NSNumber]) ?? []
    let pairs = zip(indexes, names).compactMap { rawIndex, rawName -> (Int, String)? in
      let trackId = rawIndex.intValue
      if trackId < 0 {
        return nil
      }
      return (trackId, rawName)
    }
    return Array(pairs)
  }

  private func preferredAudioTrackId(for mode: String) -> Int? {
    let tracks = availableAudioTracks
    guard !tracks.isEmpty else {
      return nil
    }

    func containsKeyword(_ name: String, keywords: [String]) -> Bool {
      let lowercased = name.lowercased()
      return keywords.contains { lowercased.contains($0) }
    }

    if mode == "original" {
      if let matched = tracks.first(where: {
        containsKeyword($0.name, keywords: ["原唱", "人声", "vocal", "original", "lead"])
      }) {
        return matched.id
      }
      return tracks.first?.id
    }

    if let matched = tracks.first(where: {
      containsKeyword($0.name, keywords: ["伴唱", "伴奏", "karaoke", "instrumental", "music", "bgm"])
    }) {
      return matched.id
    }
    return tracks.count > 1 ? tracks[1].id : tracks.first?.id
  }

  private func currentSnapshot() -> [String: Any] {
    let audioTracks = availableAudioTracks
    let videoTracks = availableVideoTracks
    let positionMs = max(currentPositionMs, lastKnownPositionMs)
    let durationMs = max(currentDurationMs, lastKnownDurationMs)
    return [
      "isPlaying": player.isPlaying,
      "isPlaybackCompleted": playbackCompleted,
      "hasVideoOutput": player.hasVideoOut,
      "playbackPositionMs": positionMs,
      "playbackDurationMs": durationMs,
      "videoTrackCount": videoTracks.count,
      "audioTrackCount": audioTracks.count,
      "pitchShiftSemitones": pitchShiftSemitones,
      "selectedAudioTrackTitle": selectedAudioTrackTitle(audioTracks: audioTracks),
      "selectedAudioChannelCount": audioTracks.count > 0 ? 2 : NSNull(),
      "playbackError": playbackError as Any
    ]
  }

  private func selectedAudioTrackTitle(audioTracks: [(id: Int, name: String)]) -> Any {
    if audioTracks.count > 1 {
      let preferredTrackId = preferredAudioTrackId(for: requestedAudioOutputMode)
      if let preferredTrackId,
         let track = audioTracks.first(where: { $0.id == preferredTrackId }) {
        return track.name
      }
      return audioTracks.first?.name ?? NSNull()
    }
    if audioTracks.count == 1 {
      return requestedAudioOutputMode == "accompaniment" ? "左声道" : "右声道"
    }
    return NSNull()
  }

  private func sendSnapshot() {
    if Thread.isMainThread {
      eventSink?(currentSnapshot())
    } else {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.eventSink?(self.currentSnapshot())
      }
    }
  }

  private func applyRequestedAudioOutputModeIfPossible() {
    if isApplyingAudioOutputMode {
      return
    }
    isApplyingAudioOutputMode = true
    defer { isApplyingAudioOutputMode = false }

    let audioTracks = availableAudioTracks
    let audioTrackCount = audioTracks.count
    guard audioTrackCount > 0 else {
      return
    }
    logAudioRouting(
      "apply mode=\(requestedAudioOutputMode) tracks=\(audioTrackCount) applied=\(currentSingleTrackAudioOutputMode ?? "nil")"
    )

    if audioTrackCount > 1 {
      if let trackId = preferredAudioTrackId(for: requestedAudioOutputMode) {
        player.currentAudioTrackIndex = Int32(trackId)
      }
      player.audioChannel = Int32(vlcAudioChannelStereo)
      currentSingleTrackAudioOutputMode = nil
      logAudioRouting(
        "multi-track selected mode=\(requestedAudioOutputMode) track=\(player.currentAudioTrackIndex) channel=\(player.audioChannel)"
      )
      return
    }

    guard let sourceMediaPath = currentSourceMediaPath else {
      return
    }
    let targetChannel = audioChannel(for: requestedAudioOutputMode)
    if currentPlaybackMediaPath == sourceMediaPath &&
      currentSingleTrackAudioOutputMode == requestedAudioOutputMode &&
      player.audioChannel == targetChannel
    {
      return
    }
    applySingleTrackAudioChannelRouting()
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "open":
      guard
        let arguments = call.arguments as? [String: Any],
        let path = arguments["path"] as? String
      else {
        result(
          FlutterError(
            code: "INVALID_ARGUMENT",
            message: "Missing media path.",
            details: nil
          )
        )
        return
      }

      if let mode = arguments["audioOutputMode"] as? String {
        requestedAudioOutputMode = mode
      }
      pitchShiftSemitones = normalizedPitchShift(
        arguments["pitchShiftSemitones"] as? Int ?? 0
      )
      logAudioRouting("open path=\(path) mode=\(requestedAudioOutputMode)")

      guard FileManager.default.fileExists(atPath: path) else {
        result(
          FlutterError(
            code: "FILE_NOT_FOUND",
            message: "本地视频文件不存在。",
            details: path
          )
        )
        return
      }

      isUserPaused = false
      isReopeningPlayer = true
      playbackCompleted = false
      playbackError = nil
      lastKnownPositionMs = 0
      lastKnownDurationMs = 0
      pendingRestoreProgress = nil
      pendingRestoreShouldResume = nil
      currentSourceMediaPath = path
      currentPlaybackMediaPath = path
      currentSingleTrackAudioOutputMode = nil
      player.delegate = self
      player.stop()
      player.media = media(for: path, singleTrackMode: nil)
      if let videoView {
        player.drawable = videoView
      }
      player.play()
      applyRequestedAudioOutputModeIfPossible()
      result(currentSnapshot())
    case "play":
      isUserPaused = false
      playbackCompleted = false
      if pendingRestoreShouldResume == false {
        pendingRestoreShouldResume = true
      }
      player.play()
      result(currentSnapshot())
    case "pause":
      isUserPaused = true
      player.pause()
      result(currentSnapshot())
    case "seekToProgress":
      guard
        let arguments = call.arguments as? [String: Any],
        let rawProgress = arguments["progress"] as? Double
      else {
        result(
          FlutterError(
            code: "INVALID_ARGUMENT",
            message: "Missing playback progress.",
            details: nil
          )
        )
        return
      }

      let clampedProgress = min(max(Float(rawProgress), 0), 1)
      playbackCompleted = false
      playbackError = nil
      player.position = clampedProgress
      let durationMs = max(currentDurationMs, lastKnownDurationMs)
      lastKnownPositionMs = Int(Float(durationMs) * clampedProgress)
      result(currentSnapshot())
    case "setAudioOutputMode":
      guard
        let arguments = call.arguments as? [String: Any],
        let mode = arguments["mode"] as? String
      else {
        result(
          FlutterError(
            code: "INVALID_ARGUMENT",
            message: "Missing audio output mode.",
            details: nil
          )
        )
        return
      }

      requestedAudioOutputMode = mode
      logAudioRouting("setAudioOutputMode mode=\(requestedAudioOutputMode)")
      applyRequestedAudioOutputModeIfPossible()
      result(currentSnapshot())
    case "setPitchShift":
      guard
        let arguments = call.arguments as? [String: Any],
        let semitones = arguments["semitones"] as? Int
      else {
        result(
          FlutterError(
            code: "INVALID_ARGUMENT",
            message: "Missing pitch shift semitones.",
            details: nil
          )
        )
        return
      }
      setPitchShift(semitones)
      result(currentSnapshot())
    case "clearMedia":
      clearMedia()
      result(currentSnapshot())
    case "dispose":
      currentSourceMediaPath = nil
      currentPlaybackMediaPath = nil
      currentSingleTrackAudioOutputMode = nil
      pendingRestoreProgress = nil
      pendingRestoreShouldResume = nil
      isUserPaused = false
      isReopeningPlayer = false
      playbackCompleted = false
      playbackError = nil
      lastKnownPositionMs = 0
      lastKnownDurationMs = 0
      eventSink = nil
      player.delegate = nil
      player.stop()
      player.media = nil
      player.drawable = nil
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func normalizedPitchShift(_ semitones: Int) -> Int {
    min(max(semitones, -6), 6)
  }

  private func setPitchShift(_ semitones: Int) {
    let normalized = normalizedPitchShift(semitones)
    guard normalized != pitchShiftSemitones else {
      return
    }
    pitchShiftSemitones = normalized
    playbackError = nil
    guard let sourceMediaPath = currentSourceMediaPath else {
      return
    }
    reopenPlayer(
      with: sourceMediaPath,
      preserve: currentPlaybackProgress,
      shouldResume: player.isPlaying,
      singleTrackMode: currentSingleTrackAudioOutputMode
    )
  }

  private func clearMedia() {
    isUserPaused = false
    isReopeningPlayer = true
    currentSourceMediaPath = nil
    currentPlaybackMediaPath = nil
    currentSingleTrackAudioOutputMode = nil
    playbackCompleted = false
    playbackError = nil
    lastKnownPositionMs = 0
    lastKnownDurationMs = 0
    pendingRestoreProgress = nil
    pendingRestoreShouldResume = nil
    player.stop()
    player.media = nil
    player.drawable = nil
    if let videoView {
      player.drawable = videoView
    }
    isReopeningPlayer = false
  }
}
