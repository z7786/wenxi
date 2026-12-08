import AVFoundation
import MediaPlayer
import Flutter

/// Audio session and lock-screen controls for the existing libmpv player.
final class AppleBackgroundPlayback {
  private var session = ""
  private var channel: FlutterMethodChannel?
  private var active = false
  private var observers = [NSObjectProtocol]()
  private var commands = [(MPRemoteCommand, Any)]()

  func begin(session: String, channel: FlutterMethodChannel) {
    end()
    self.session = session
    self.channel = channel
  }

  func update(enabled: Bool, playing: Bool, title: String) throws {
    if !enabled { clear(deactivate: !playing); return }
    if observers.isEmpty {
      let center = NotificationCenter.default
      observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
        object: nil, queue: .main) { [weak self] note in
          if (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue ==
              AVAudioSession.InterruptionType.began.rawValue { self?.send("pause") }
        })
      observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification,
        object: nil, queue: .main) { [weak self] note in
          if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ==
              AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.send("pause") }
        })
      let remote = MPRemoteCommandCenter.shared()
      add(remote.playCommand, "play")
      add(remote.pauseCommand, "pause")
      add(remote.togglePlayPauseCommand, "toggle")
      add(remote.stopCommand, "pause")
      remote.skipBackwardCommand.preferredIntervals = [15]
      remote.skipForwardCommand.preferredIntervals = [15]
      add(remote.skipBackwardCommand, "rewind")
      add(remote.skipForwardCommand, "forward")
    }
    if playing && !active {
      let audio = AVAudioSession.sharedInstance()
      try audio.setCategory(.playback, mode: .moviePlayback)
      try audio.setActive(true)
      active = true
    } else if !playing && active {
      // mpv has already paused before the controller publishes this state.
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      active = false
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = [
      MPMediaItemPropertyTitle: title,
      MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
    ]
  }

  private func add(_ command: MPRemoteCommand, _ action: String) {
    command.isEnabled = true
    let token = command.addTarget { [weak self] _ in
      guard let self, !self.session.isEmpty else { return .commandFailed }
      DispatchQueue.main.async { self.send(action) }
      return .success
    }
    commands.append((command, token))
  }

  private func send(_ action: String) {
    guard !session.isEmpty else { return }
    channel?.invokeMethod("action", arguments: ["session": session, "action": action])
  }

  private func clear(deactivate: Bool = true) {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers.removeAll()
    for (command, target) in commands { command.removeTarget(target); command.isEnabled = false }
    commands.removeAll()
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    if active && deactivate {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    if deactivate { active = false }
  }

  func end() { clear(); session = ""; channel = nil }
}
