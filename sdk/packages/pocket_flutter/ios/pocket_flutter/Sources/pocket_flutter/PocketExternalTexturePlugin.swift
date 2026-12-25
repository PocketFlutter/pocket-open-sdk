#if os(iOS)
import Flutter
#elseif os(macOS)
import FlutterMacOS
#endif
import CoreVideo
import Foundation
import IOSurface
import Metal

// ---- Rust C-ABI structs & entry points (`sdk/native/include/pocket_flutter.h`) ----

private struct PocketGpuBackendInfoC {
  var backend: UInt32 = 0
  var isParavirtual: UInt32 = 0
  var hasWgpu: UInt32 = 0
  var reserved: UInt32 = 0
  var rawDeviceHandle: UnsafeMutableRawPointer? = nil
  var deviceName: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

private struct PocketGpuSurfaceDescC {
  var width: UInt32
  var height: UInt32
  var pixelFormat: UInt32
  var bufferCount: UInt32
  var backend: UInt32
  var nativeSurfaceHandle: UInt64
  var externalSubmit: UnsafeMutableRawPointer?
  var externalUserData: UnsafeMutableRawPointer?
}

private struct PocketGpuSubmitResultC {
  var activeBackend: UInt32 = 0
  var usedCpuFallback: UInt32 = 0
  var frameIndex: UInt64 = 0
  var fenceValue: UInt64 = 0
  var width: UInt32 = 0
  var height: UInt32 = 0
  var drawCalls: UInt32 = 0
  var skinnedVertices: UInt32 = 0
  var trianglesSubmitted: UInt32 = 0
  var trianglesRasterized: UInt32 = 0
  var transparentTriangles: UInt32 = 0
  var texturesCached: UInt32 = 0
  var pixelsWritten: UInt64 = 0
}

@_silgen_name("pocket_threert_gpu_backend_info")
private func pocket_threert_gpu_backend_info(_ outInfo: UnsafeMutablePointer<PocketGpuBackendInfoC>) -> Int32

@_silgen_name("pocket_threert_gpu_create_surface")
private func pocket_threert_gpu_create_surface(
  _ desc: UnsafePointer<PocketGpuSurfaceDescC>,
  _ outSurfaceId: UnsafeMutablePointer<UInt64>
) -> Int32

@_silgen_name("pocket_threert_gpu_resize_surface")
private func pocket_threert_gpu_resize_surface(_ surfaceId: UInt64, _ width: UInt32, _ height: UInt32) -> Int32

@_silgen_name("pocket_threert_gpu_bind_surface_handle")
private func pocket_threert_gpu_bind_surface_handle(_ surfaceId: UInt64, _ nativeHandle: UInt64) -> Int32

@_silgen_name("pocket_threert_gpu_submit_frame")
private func pocket_threert_gpu_submit_frame(
  _ surfaceId: UInt64,
  _ packetBytes: UnsafePointer<UInt8>,
  _ packetLen: Int,
  _ outRgbaFallback: UnsafeMutablePointer<UInt8>?,
  _ outRgbaLen: Int,
  _ outResult: UnsafeMutablePointer<PocketGpuSubmitResultC>?
) -> Int32

@_silgen_name("pocket_threert_gpu_destroy_surface")
private func pocket_threert_gpu_destroy_surface(_ surfaceId: UInt64) -> Int32

/// Thin zero-copy Metal `FlutterTexture` host shell for iOS & macOS.
///
/// All shader compilation, PK3G decoding, skinning, and GPU rendering happen
/// inside Rust's unified `wgpu` core (`sdk/native/src/threert_gpu/wgpu_renderer`).
/// This shell owns only the `CVMetalTextureCache` + triple-buffered `IOSurface`
/// `CVPixelBuffer` ring sharing the exact `MTLDevice` created by `wgpu`.
public final class PocketExternalTexturePlugin: NSObject, FlutterPlugin {
  private static let channelName = "pocket_flutter/external_texture"
  private static let maxTextureDimension = 4096
  private static let pixelFormatBgra8: UInt32 = 1
  private static let backendMetal: UInt32 = 1

  private weak var textureRegistry: FlutterTextureRegistry?
  private var channel: FlutterMethodChannel?
  private let renderQueue = DispatchQueue(
    label: "dev.pocket.pocket_flutter.external_texture.wgpu",
    qos: .userInteractive
  )

  private let textureCache: CVMetalTextureCache?
  private let deviceName: String
  private let isParavirtualDevice: Bool
  private let isMetalReady: Bool

  private var sessions: [Int64: PocketMetalTextureSession] = [:]
  private let sessionsLock = NSLock()

  public static func register(with registrar: FlutterPluginRegistrar) {
    let messenger = Self.extractMessenger(registrar)
    let textures = Self.extractTextures(registrar)
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    let instance = PocketExternalTexturePlugin(textureRegistry: textures, channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  private init(textureRegistry: FlutterTextureRegistry, channel: FlutterMethodChannel) {
    self.textureRegistry = textureRegistry
    self.channel = channel

    var info = PocketGpuBackendInfoC()
    let infoOk = pocket_threert_gpu_backend_info(&info) == 0 && info.hasWgpu != 0

    let sharedDevice: MTLDevice?
    if infoOk, let rawPtr = info.rawDeviceHandle {
      sharedDevice = Unmanaged<AnyObject>.fromOpaque(rawPtr).takeUnretainedValue() as? MTLDevice
    } else {
      sharedDevice = MTLCreateSystemDefaultDevice()
    }

    if let dev = sharedDevice {
      let name = Self.decodeDeviceName(info.deviceName, fallback: dev.name)
      #if targetEnvironment(simulator)
      let paravirt = true
      #else
      let paravirt = info.isParavirtual != 0
        || name.lowercased().contains("paravirt")
        || name.lowercased().contains("virtual")
      #endif
      var createdCache: CVMetalTextureCache?
      let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &createdCache)
      if status == kCVReturnSuccess, let validCache = createdCache {
        self.textureCache = validCache
        self.deviceName = name
        self.isParavirtualDevice = paravirt
        self.isMetalReady = true
      } else {
        self.textureCache = nil
        self.deviceName = name
        self.isParavirtualDevice = paravirt
        self.isMetalReady = false
      }
    } else {
      self.textureCache = nil
      self.deviceName = "unavailable"
      self.isParavirtualDevice = false
      self.isMetalReady = false
    }
    super.init()
  }

  deinit {
    disposeAllSessions()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "getBackend":
      result([
        "backend": isMetalReady ? "metal" : "none",
        "deviceName": deviceName,
        "isParavirtual": isParavirtualDevice,
      ])
    case "createTexture":
      handleCreateTexture(args: args, result: result)
    case "resizeTexture":
      handleResizeTexture(args: args, result: result)
    case "submitFrame":
      handleSubmitFrame(args: args, result: result)
    case "disposeTexture":
      handleDisposeTexture(args: args, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleCreateTexture(args: [String: Any], result: @escaping FlutterResult) {
    guard isMetalReady, let cache = textureCache, let registry = textureRegistry else {
      result(FlutterError(code: "gpu_unavailable", message: "Metal wgpu backend unavailable", details: nil))
      return
    }
    guard let rawW = Self.readInt(args["width"]), let rawH = Self.readInt(args["height"]),
          rawW > 0, rawH > 0 else {
      result(FlutterError(code: "invalid_argument", message: "width and height must be positive", details: nil))
      return
    }
    let width = min(rawW, Self.maxTextureDimension)
    let height = min(rawH, Self.maxTextureDimension)
    let bufferCount = min(max(Self.readInt(args["bufferCount"]) ?? 3, 2), 3)

    guard let session = PocketMetalTextureSession(
      width: width,
      height: height,
      bufferCount: bufferCount,
      textureCache: cache
    ) else {
      result(FlutterError(code: "texture_alloc_failed", message: "Failed to allocate IOSurface ring", details: nil))
      return
    }

    var desc = PocketGpuSurfaceDescC(
      width: UInt32(width),
      height: UInt32(height),
      pixelFormat: Self.pixelFormatBgra8,
      bufferCount: UInt32(bufferCount),
      backend: Self.backendMetal,
      nativeSurfaceHandle: session.primaryMetalTexturePtr,
      externalSubmit: nil,
      externalUserData: nil
    )
    var rustSurfaceId: UInt64 = 0
    guard pocket_threert_gpu_create_surface(&desc, &rustSurfaceId) == 0, rustSurfaceId != 0 else {
      session.releaseResources()
      result(FlutterError(code: "surface_create_failed", message: "Failed to create Rust wgpu surface", details: nil))
      return
    }

    session.rustSurfaceId = rustSurfaceId
    let textureId = registry.register(session)
    session.textureId = textureId
    sessionsLock.lock()
    sessions[textureId] = session
    sessionsLock.unlock()

    result([
      "textureId": textureId,
      "width": width,
      "height": height,
      "backend": "metal",
      "nativeHandle": session.primaryNativeHandle,
      "surfaceId": Int64(bitPattern: rustSurfaceId),
    ])
  }

  private func handleResizeTexture(args: [String: Any], result: @escaping FlutterResult) {
    guard let textureId = Self.readInt64(args["textureId"]),
          let rawW = Self.readInt(args["width"]), let rawH = Self.readInt(args["height"]),
          rawW > 0, rawH > 0 else {
      result(FlutterError(code: "invalid_argument", message: "Valid textureId, width, height required", details: nil))
      return
    }
    let width = min(rawW, Self.maxTextureDimension)
    let height = min(rawH, Self.maxTextureDimension)

    sessionsLock.lock()
    let session = sessions[textureId]
    sessionsLock.unlock()
    guard let target = session, let cache = textureCache else {
      result(FlutterError(code: "texture_not_found", message: "Unknown textureId \(textureId)", details: nil))
      return
    }

    renderQueue.async {
      let ok = target.resize(width: width, height: height, textureCache: cache)
        && pocket_threert_gpu_resize_surface(target.rustSurfaceId, UInt32(width), UInt32(height)) == 0
      let resizedWidth = target.width
      let resizedHeight = target.height
      let nativeHandle = target.primaryNativeHandle
      let surfaceId = Int64(bitPattern: target.rustSurfaceId)
      DispatchQueue.main.async {
        if ok {
          result([
            "textureId": textureId,
            "width": resizedWidth,
            "height": resizedHeight,
            "backend": "metal",
            "nativeHandle": nativeHandle,
            "surfaceId": surfaceId,
          ])
        } else {
          result(FlutterError(code: "texture_resize_failed", message: "Failed to resize IOSurface ring", details: nil))
        }
      }
    }
  }

  private func handleSubmitFrame(args: [String: Any], result: @escaping FlutterResult) {
    guard let textureId = Self.readInt64(args["textureId"]),
          let rawPacket = Self.extractPacketData(args) else {
      result(Self.failedSubmitPayload())
      return
    }
    sessionsLock.lock()
    let session = sessions[textureId]
    sessionsLock.unlock()
    guard let target = session else {
      result(Self.failedSubmitPayload())
      return
    }

    renderQueue.async { [weak self] in
      guard !target.isDisposed, let slot = target.acquireWritableSlot() else {
        DispatchQueue.main.async { result(Self.failedSubmitPayload()) }
        return
      }
      let startNs = DispatchTime.now().uptimeNanoseconds
      var submitOut = PocketGpuSubmitResultC()
      let rc: Int32 = withExtendedLifetime(slot) {
        _ = pocket_threert_gpu_bind_surface_handle(target.rustSurfaceId, slot.metalTexturePtr)

        // Zero-copy Metal path: Rust wgpu renders directly into slot's IOSurface MTLTexture.
        var submitRc: Int32 = rawPacket.withUnsafeBytes { rawBuf in
          guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return -1 }
          return pocket_threert_gpu_submit_frame(
            target.rustSurfaceId,
            base,
            rawPacket.count,
            nil,
            0,
            &submitOut
          )
        }

        // Safe fallback to locked CVPixelBuffer write if zero-copy HAL interop failed.
        if submitRc != 0 || submitOut.usedCpuFallback != 0 {
          if CVPixelBufferLockBaseAddress(slot.pixelBuffer, []) == kCVReturnSuccess {
            defer { CVPixelBufferUnlockBaseAddress(slot.pixelBuffer, []) }
            if let dst = CVPixelBufferGetBaseAddress(slot.pixelBuffer)?.assumingMemoryBound(to: UInt8.self) {
              let bytesPerRow = CVPixelBufferGetBytesPerRow(slot.pixelBuffer)
              let tightRow = target.width * 4
              if bytesPerRow == tightRow {
                _ = pocket_threert_gpu_bind_surface_handle(target.rustSurfaceId, 0)
                submitRc = rawPacket.withUnsafeBytes { rawBuf in
                  guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                  return pocket_threert_gpu_submit_frame(
                    target.rustSurfaceId,
                    base,
                    rawPacket.count,
                    dst,
                    tightRow * target.height,
                    &submitOut
                  )
                }
              }
            }
          }
        }
        return submitRc
      }

      let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000.0
      guard rc == 0 else {
        target.abortSlot(index: slot.index, generation: slot.generation)
        DispatchQueue.main.async { result(Self.failedSubmitPayload()) }
        return
      }

      target.markSlotCompleted(index: slot.index, generation: slot.generation)
      DispatchQueue.main.async { [weak self] in
        if !target.isDisposed {
          self?.textureRegistry?.textureFrameAvailable(textureId)
        }
        result([
          "ok": true,
          "gpuFrameMs": elapsedMs,
          "drawCalls": Int(submitOut.drawCalls),
          "triangles": Int(submitOut.trianglesSubmitted),
          "trianglesSubmitted": Int(submitOut.trianglesSubmitted),
          "activeBackend": submitOut.usedCpuFallback != 0 ? "none" : "metal",
          "usedCpuFallback": submitOut.usedCpuFallback != 0,
          "frameIndex": Int64(bitPattern: submitOut.frameIndex),
          "fenceValue": Int64(bitPattern: submitOut.fenceValue),
        ])
      }
    }
  }

  private func handleDisposeTexture(args: [String: Any], result: @escaping FlutterResult) {
    guard let textureId = Self.readInt64(args["textureId"]) else {
      result(nil)
      return
    }
    sessionsLock.lock()
    let removed = sessions.removeValue(forKey: textureId)
    sessionsLock.unlock()

    if let session = removed {
      session.markDisposed()
      textureRegistry?.unregisterTexture(textureId)
      let cache = textureCache
      renderQueue.async {
        if session.rustSurfaceId != 0 {
          _ = pocket_threert_gpu_destroy_surface(session.rustSurfaceId)
          session.rustSurfaceId = 0
        }
        session.releaseResources()
        if let cache = cache {
          CVMetalTextureCacheFlush(cache, 0)
        }
        DispatchQueue.main.async { result(nil) }
      }
    } else {
      result(nil)
    }
  }

  private func disposeAllSessions() {
    sessionsLock.lock()
    let all = sessions
    sessions.removeAll()
    sessionsLock.unlock()

    for (id, session) in all {
      session.markDisposed()
      textureRegistry?.unregisterTexture(id)
    }
    let sessionsToDestroy = Array(all.values)
    let cache = textureCache
    guard !sessionsToDestroy.isEmpty || cache != nil else { return }
    renderQueue.async {
      for session in sessionsToDestroy {
        if session.rustSurfaceId != 0 {
          _ = pocket_threert_gpu_destroy_surface(session.rustSurfaceId)
          session.rustSurfaceId = 0
        }
        session.releaseResources()
      }
      if let cache = cache {
        CVMetalTextureCacheFlush(cache, 0)
      }
    }
  }

  private static func failedSubmitPayload() -> [String: Any] {
    ["ok": false, "gpuFrameMs": 0.0, "drawCalls": 0, "triangles": 0, "trianglesSubmitted": 0]
  }

  private static func extractPacketData(_ args: [String: Any]) -> Data? {
    let raw = args["packetBytes"] ?? args["packet"]
    if let typed = raw as? FlutterStandardTypedData { return typed.data }
    if let bytes = raw as? [UInt8] { return Data(bytes) }
    return nil
  }

  private static func decodeDeviceName<T>(_ tuple: T, fallback: String) -> String {
    withUnsafeBytes(of: tuple) { raw in
      let bytes = raw.prefix { $0 != 0 }
      if bytes.isEmpty { return fallback }
      return String(decoding: bytes, as: UTF8.self)
    }
  }

  private static func extractMessenger(_ registrar: FlutterPluginRegistrar) -> FlutterBinaryMessenger {
    #if os(macOS)
    return registrar.messenger
    #else
    return registrar.messenger()
    #endif
  }

  private static func extractTextures(_ registrar: FlutterPluginRegistrar) -> FlutterTextureRegistry {
    #if os(macOS)
    return registrar.textures
    #else
    return registrar.textures()
    #endif
  }

  private static func readInt(_ raw: Any?) -> Int? {
    if let v = raw as? Int { return v }
    if let n = raw as? NSNumber { return n.intValue }
    return nil
  }

  private static func readInt64(_ raw: Any?) -> Int64? {
    if let v = raw as? Int64 { return v }
    if let v = raw as? Int { return Int64(v) }
    if let n = raw as? NSNumber { return n.int64Value }
    return nil
  }
}

/// Triple-buffered `IOSurface`-backed `CVPixelBuffer` ring implementing `FlutterTexture`.
private final class PocketMetalTextureSession: NSObject, FlutterTexture {
  struct RingSlot {
    let pixelBuffer: CVPixelBuffer
    let cvMetalTexture: CVMetalTexture
    let metalTexture: MTLTexture
    let metalTexturePtr: UInt64
    let nativeHandle: Int64
    var inFlight: Bool
  }

  struct AcquiredSlot {
    let index: Int
    let generation: UInt64
    let pixelBuffer: CVPixelBuffer
    let cvMetalTexture: CVMetalTexture
    let metalTexture: MTLTexture
    let metalTexturePtr: UInt64
  }

  var textureId: Int64 = -1
  var rustSurfaceId: UInt64 = 0
  private let lock = NSLock()
  private var slots: [RingSlot] = []
  private var bufferCount: Int
  private(set) var width: Int
  private(set) var height: Int
  private var latestCompletedBuffer: CVPixelBuffer?
  private var latestCompletedIndex: Int = -1
  private var writeCursor: Int = 0
  private var ringGeneration: UInt64 = 1
  private var disposed: Bool = false

  var isDisposed: Bool {
    lock.lock(); defer { lock.unlock() }
    return disposed
  }

  var primaryNativeHandle: Int64 {
    lock.lock(); defer { lock.unlock() }
    return slots.first?.nativeHandle ?? 0
  }

  var primaryMetalTexturePtr: UInt64 {
    lock.lock(); defer { lock.unlock() }
    return slots.first?.metalTexturePtr ?? 0
  }

  init?(width: Int, height: Int, bufferCount: Int, textureCache: CVMetalTextureCache) {
    self.width = width
    self.height = height
    self.bufferCount = bufferCount
    super.init()
    guard let allocated = Self.allocateRing(width: width, height: height, count: bufferCount, textureCache: textureCache) else {
      return nil
    }
    self.slots = allocated
    self.latestCompletedBuffer = allocated.first?.pixelBuffer
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    let buffer = disposed ? nil : latestCompletedBuffer
    lock.unlock()
    return buffer.map { Unmanaged.passRetained($0) }
  }

  func acquireWritableSlot() -> AcquiredSlot? {
    lock.lock(); defer { lock.unlock() }
    guard !disposed, !slots.isEmpty else { return nil }
    let count = slots.count
    for offset in 0..<count {
      let idx = (writeCursor + offset) % count
      if idx != latestCompletedIndex && !slots[idx].inFlight {
        slots[idx].inFlight = true
        writeCursor = (idx + 1) % count
        return AcquiredSlot(
          index: idx,
          generation: ringGeneration,
          pixelBuffer: slots[idx].pixelBuffer,
          cvMetalTexture: slots[idx].cvMetalTexture,
          metalTexture: slots[idx].metalTexture,
          metalTexturePtr: slots[idx].metalTexturePtr
        )
      }
    }
    for idx in 0..<count where !slots[idx].inFlight {
      slots[idx].inFlight = true
      writeCursor = (idx + 1) % count
      return AcquiredSlot(
        index: idx,
        generation: ringGeneration,
        pixelBuffer: slots[idx].pixelBuffer,
        cvMetalTexture: slots[idx].cvMetalTexture,
        metalTexture: slots[idx].metalTexture,
        metalTexturePtr: slots[idx].metalTexturePtr
      )
    }
    return nil
  }

  func markSlotCompleted(index: Int, generation: UInt64) {
    lock.lock(); defer { lock.unlock() }
    guard !disposed, generation == ringGeneration, index >= 0, index < slots.count else { return }
    slots[index].inFlight = false
    latestCompletedIndex = index
    latestCompletedBuffer = slots[index].pixelBuffer
  }

  func abortSlot(index: Int, generation: UInt64) {
    lock.lock(); defer { lock.unlock() }
    guard generation == ringGeneration, index >= 0, index < slots.count else { return }
    slots[index].inFlight = false
  }

  func resize(width newWidth: Int, height newHeight: Int, textureCache: CVMetalTextureCache) -> Bool {
    lock.lock()
    if disposed { lock.unlock(); return false }
    if width == newWidth && height == newHeight { lock.unlock(); return true }
    let count = bufferCount
    lock.unlock()

    guard let newSlots = Self.allocateRing(width: newWidth, height: newHeight, count: count, textureCache: textureCache) else {
      return false
    }
    lock.lock(); defer { lock.unlock() }
    guard !disposed else { return false }
    ringGeneration &+= 1
    slots = newSlots
    width = newWidth
    height = newHeight
    latestCompletedIndex = -1
    writeCursor = 0
    if latestCompletedBuffer == nil { latestCompletedBuffer = newSlots.first?.pixelBuffer }
    CVMetalTextureCacheFlush(textureCache, 0)
    return true
  }

  func markDisposed() {
    lock.lock(); disposed = true; lock.unlock()
  }

  func releaseResources() {
    lock.lock()
    disposed = true
    ringGeneration &+= 1
    slots.removeAll()
    latestCompletedBuffer = nil
    latestCompletedIndex = -1
    lock.unlock()
  }

  private static func allocateRing(
    width: Int,
    height: Int,
    count: Int,
    textureCache: CVMetalTextureCache
  ) -> [RingSlot]? {
    let attrs: [CFString: Any] = [
      kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
      kCVPixelBufferMetalCompatibilityKey: true,
      kCVPixelBufferCGImageCompatibilityKey: true,
    ]
    var ring = [RingSlot]()
    ring.reserveCapacity(count)

    for _ in 0..<count {
      var pbOut: CVPixelBuffer?
      guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pbOut) == kCVReturnSuccess,
            let pb = pbOut else { return nil }
      var cvTexOut: CVMetalTexture?
      guard CVMetalTextureCacheCreateTextureFromImage(
        kCFAllocatorDefault, textureCache, pb, nil, .bgra8Unorm, width, height, 0, &cvTexOut
      ) == kCVReturnSuccess,
            let cvTex = cvTexOut,
            let mtlTex = CVMetalTextureGetTexture(cvTex) else { return nil }

      let mtlPtr = UInt64(UInt(bitPattern: Unmanaged.passUnretained(mtlTex as AnyObject).toOpaque()))
      let ioId: Int64 = CVPixelBufferGetIOSurface(pb)
        .map { Int64(IOSurfaceGetID($0.takeUnretainedValue())) } ?? 0
      ring.append(RingSlot(
        pixelBuffer: pb,
        cvMetalTexture: cvTex,
        metalTexture: mtlTex,
        metalTexturePtr: mtlPtr,
        nativeHandle: ioId,
        inFlight: false
      ))
    }
    return ring
  }
}
