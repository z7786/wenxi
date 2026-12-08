#if canImport(Flutter)
  import Flutter
  import UIKit
#elseif canImport(FlutterMacOS)
  import FlutterMacOS
#endif

// This class creates and manipulates the different types of FlutterTexture,
// handles resizing, rendering calls, and notify Flutter when a new frame is
// available to render.
//
// To improve the user experience, a worker is used to execute heavy tasks on a
// dedicated thread.
public class VideoOutput: NSObject {
  // Will be called on the main thread
  public typealias TextureUpdateCallback = (Int64, CGSize) -> Void

  private static let isSimulator: Bool = {
    let isSim: Bool
    #if targetEnvironment(simulator)
      isSim = true
    #else
      isSim = false
    #endif
    return isSim
  }()

  private let handle: OpaquePointer
  private let enableHardwareAcceleration: Bool
  private let registry: FlutterTextureRegistry
  private let textureUpdateCallback: TextureUpdateCallback
  private let worker: Worker = .init()
  private var width: Int64?
  private var height: Int64?
  private var texture: ResizableTextureProtocol!
  private var textureId: Int64 = -1
  private var currentSize: CGSize = CGSize.zero
  private var disposed: Bool = false
  // A lifecycle callback must finish any in-flight GPU work before iOS suspends.
  // Never hold this lock while synchronously dispatching back to the main thread.
  private let renderLock = NSLock()
  private var suspended = false
  private var savedVideoTrack: String?
  private var hardwareTexture = false
  private var lifecycleObservers = [NSObjectProtocol]()

  init(
    handle: Int64,
    configuration: VideoOutputConfiguration,
    registry: FlutterTextureRegistry,
    textureUpdateCallback: @escaping TextureUpdateCallback
  ) {
    let handle = OpaquePointer(bitPattern: Int(handle))
    assert(handle != nil, "handle casting")

    self.handle = handle!
    width = configuration.width
    height = configuration.height
    enableHardwareAcceleration = configuration.enableHardwareAcceleration
    self.registry = registry
    self.textureUpdateCallback = textureUpdateCallback

    super.init()

    #if os(iOS)
      suspended = UIApplication.shared.applicationState != .active
      let center = NotificationCenter.default
      for name in [UIApplication.willResignActiveNotification, UIScene.willDeactivateNotification] {
        lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in self?.setSuspended(true)
        })
      }
      for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
        lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in self?.setSuspended(false)
        })
      }
    #endif

    worker.enqueue {
      self._init()
    }
  }

  deinit {
    for observer in lifecycleObservers { NotificationCenter.default.removeObserver(observer) }
    worker.cancel()

    disposed = true
    disposeTextureId()
  }

  public func setSize(width: Int64?, height: Int64?) {
    worker.enqueue {
      self.width = width
      self.height = height
    }
  }

  private func _init() {
    renderLock.lock()
    let enableHardwareAcceleration =
      VideoOutput.isSimulator || suspended ? false : enableHardwareAcceleration
    hardwareTexture = enableHardwareAcceleration

    NSLog(
      "VideoOutput: enableHardwareAcceleration: \(enableHardwareAcceleration)"
    )

    if VideoOutput.isSimulator {
      NSLog(
        "VideoOutput: warning: hardware rendering is disabled in the iOS simulator, due to an incompatibility with OpenGL ES"
      )
    }

    if enableHardwareAcceleration {
      texture = SafeResizableTexture(
        TextureHW(
          handle: handle,
          // Use `weak self` to prevent memory leaks
          updateCallback: { [weak self]() in
            guard let that = self else {
              return
            }
            that.updateCallback()
          }
        )
      )
    } else {
      texture = SafeResizableTexture(
        TextureSW(
          handle: handle,
          // Use `weak self` to prevent memory leaks
          updateCallback: { [weak self]() in
            guard let that = self else {
              return
            }
            that.updateCallback()
          }
        )
      )
    }

    renderLock.unlock()
    DispatchQueue.main.sync { [weak self]() in
      guard let that = self else {
        return
      }
      that.registerTextureId()
      if that.suspended { that.suspendVideoTrack() }
    }
  }

  // Must be run on the main thread
  private func registerTextureId() {
    // Textures must be registered on the platform thread.
    textureId = registry.register(texture)
    // textureUpdateCallback must run on the main thread
    textureUpdateCallback(textureId, CGSize(width: 0, height: 0))
  }

  private func disposeTextureId() {
    let registry_ = self.registry
    let textureId_ = self.textureId
    textureId = -1
    DispatchQueue.main.async {
      // Textures must be unregistered on the platform thread
      registry_.unregisterTexture(textureId_)
    }
  }

  public func updateCallback() {
    worker.enqueue {
      self._updateCallback()
    }
  }

  private func _updateCallback() {
    let size = videoSize

    if size.width == 0 || size.height == 0 {
      return
    }

    renderLock.lock()
    if suspended || disposed { renderLock.unlock(); return }
    let resized = currentSize != size
    if resized {
      currentSize = size

      texture.resize(size)
    }
    texture.render(size)
    renderLock.unlock()
    DispatchQueue.main.sync { [weak self] in
      guard let that = self else { return }
      if that.suspended { return }
      if resized { that.textureUpdateCallback(that.textureId, size) }
      // Textures must be marked as available from the main thread
      that.registry.textureFrameAvailable(that.textureId)
    }
  }

  // Runs on the main thread. Disabling the video track also prevents mpv from
  // waiting for frames that the background texture intentionally cannot render.
  private func setSuspended(_ value: Bool) {
    renderLock.lock()
    let changed = suspended != value
    if changed && value {
      texture?.finishRendering()
      // Release GL resources while the app is still active. Keep a software mpv
      // context for audio-only operation and for safe background destruction.
      if hardwareTexture, let safe = texture as? SafeResizableTexture {
        safe.replace { TextureSW(handle: handle, updateCallback: { [weak self] in self?.updateCallback() }) }
        hardwareTexture = false
        currentSize = .zero
      }
    } else if changed && !value && !VideoOutput.isSimulator && enableHardwareAcceleration,
              let safe = texture as? SafeResizableTexture {
      safe.replace { TextureHW(handle: handle, updateCallback: { [weak self] in self?.updateCallback() }) }
      hardwareTexture = true
      currentSize = .zero
    }
    suspended = value
    renderLock.unlock()
    guard changed else { return }
    if value {
      suspendVideoTrack()
    } else {
      if let track = savedVideoTrack {
        mpv_set_property_string(handle, "vid", track)
        savedVideoTrack = nil
      }
      updateCallback()
    }
  }

  private func suspendVideoTrack() {
    guard savedVideoTrack == nil else { return }
    if let track = mpv_get_property_string(handle, "vid") {
      savedVideoTrack = String(cString: track)
      mpv_free(track)
    }
    mpv_set_property_string(handle, "vid", "no")
  }

    private var videoSize: CGSize {
        // fixed size
        if width != nil && height != nil {
            return CGSize(
                width: Double(width!),
                height: Double(height!)
            )
        }
        
        let params = MPVHelpers.getVideoOutParams(handle)
        return CGSize(
            width: Double(width ?? (params.rotate == 0 || params.rotate == 180
                                    ? params.dw
                                    : params.dh)),
            height: Double(height ?? (params.rotate == 0 || params.rotate == 180
                                      ? params.dh
                                      : params.dw))
        )
  }
}
