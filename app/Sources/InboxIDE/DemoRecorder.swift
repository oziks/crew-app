import AVFoundation
import AppKit
import CoreVideo

// The demo's camera: Crew's own window drawn into video frames (the selftest's cacheDisplay path), each frame at the
// time it was drawn, into a ProRes .mov. The display is drawn straight into the encoder's pixel buffers, no copy. Never
// the screen: only this window's views, so nothing else on the user's screen and no permission. shoot.sh turns the .mov
// (variable frame rate) into the clip at a constant 60 fps.
@MainActor
final class DemoRecorder {
  private let view: NSView
  private let writer: AVAssetWriter
  private let input: AVAssetWriterInput
  private let adaptor: AVAssetWriterInputPixelBufferAdaptor
  private var start: CFTimeInterval = 0
  private(set) var frames = 0
  private(set) var dropped = 0
  let pixels: CGSize

  init(view: NSView, to url: URL) throws {
    self.view = view
    let scale = view.window?.backingScaleFactor ?? 2
    pixels = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
    try? FileManager.default.removeItem(at: url)
    writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.proRes422HQ, AVVideoWidthKey: Int(pixels.width), AVVideoHeightKey: Int(pixels.height),
    ])
    input.expectsMediaDataInRealTime = true
    adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
      kCVPixelBufferWidthKey as String: Int(pixels.width), kCVPixelBufferHeightKey as String: Int(pixels.height),
    ])
    writer.add(input)
  }

  // Seconds since the first frame: the clock the cursor, focus and keys logs use too.
  var now: Double { start == 0 ? 0 : CACurrentMediaTime() - start }

  func begin() {
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    start = CACurrentMediaTime()
    tick()
  }

  // As often as the main thread allows, 60 a second at most, and never all of it: a slow frame (a big shadow drawn
  // at 2x) leaves the app as long again to run the scene, so the pace of the scene stays a person's.
  private var stopped = false
  private(set) var busy: Double = 0
  private func tick() {
    guard !stopped else { return }
    let t0 = CACurrentMediaTime()
    capture()
    let spent = CACurrentMediaTime() - t0
    busy += spent
    let next = max(1.0 / 60 - spent, spent * 0.8)
    DispatchQueue.main.asyncAfter(deadline: .now() + next) { MainActor.assumeIsolated { self.tick() } }
  }

  let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

  func capture() {
    guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { dropped += 1; return }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
    guard let buffer else { dropped += 1; return }
    let at = CMTime(seconds: CACurrentMediaTime() - start, preferredTimescale: 600)
    CVPixelBufferLockBaseAddress(buffer, [])
    var base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)
    var drawn = false
    // The window as the window server composited it (fast, on the GPU), when macOS gives this app its own window;
    // else the views drawn again by AppKit (slower: shadows and blurs are drawn in software).
    if let image = windowImage(), let ctx = CGContext(data: base, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8,
                                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) {
      // Behind the window's rounded corners: the look's own ground, not a white corner on a dark window.
      ctx.setFillColor(CGColor(gray: dark ? 0.08 : 1, alpha: 1))
      ctx.fill(CGRect(origin: .zero, size: pixels))
      ctx.interpolationQuality = .high
      ctx.draw(image, in: CGRect(origin: .zero, size: pixels))
      drawn = true
    } else if let rep = NSBitmapImageRep(bitmapDataPlanes: &base, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bitmapFormat: [.alphaFirst], bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), bitsPerPixel: 32) {
      rep.size = view.bounds.size
      view.cacheDisplay(in: view.bounds, to: rep)
      drawn = true
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    if drawn, adaptor.append(buffer, withPresentationTime: at) { frames += 1 } else { dropped += 1 }
  }

  // CGWindowListCreateImage, looked up at run time (the macOS 15 SDK hides it), for this app's own window only.
  private typealias WindowImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  private static let windowImageFn: WindowImage? = {
    guard ProcessInfo.processInfo.environment["DEMO_CAPTURE"] != "views",
          let h = dlopen(nil, RTLD_NOW), let f = dlsym(h, "CGWindowListCreateImage") else { return nil }
    return unsafeBitCast(f, to: WindowImage.self)
  }()
  private var windowWorks = true
  private func windowImage() -> CGImage? {
    guard windowWorks, let fn = Self.windowImageFn, let w = view.window else { return nil }
    // .optionIncludingWindow (8), .boundsIgnoreFraming (1) | .bestResolution (8)
    let image = fn(.null, 8, UInt32(w.windowNumber), 1 | 8)?.takeRetainedValue()
    if image == nil || image!.width < Int(pixels.width) / 2 { windowWorks = false; return nil }
    return image
  }

  func finish() async {
    stopped = true
    capture() // the last still, at its own time
    input.markAsFinished()
    await writer.finishWriting()
  }
}
