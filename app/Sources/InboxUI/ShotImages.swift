import AppKit
import ImageIO
import InboxCore

// Screenshots read for the gallery: a file's pixel size from its header only, and thumbnails decoded by ImageIO at
// the size their tile needs (ShotGallery.decodeSize), off the main thread, cached in memory by file and size. The
// full image (the viewer) is decoded once and cached apart, a few at a time.
public enum ShotImages {
  private final class Box: @unchecked Sendable { let cache = NSCache<NSString, NSImage>(); let sizes = NSCache<NSString, NSValue>() }
  private static let box: Box = {
    let b = Box()
    b.cache.totalCostLimit = 96 << 20 // decoded bytes: ~60 thumbnails and a few full screenshots
    return b
  }()

  // The file's pixel size, read from its header (no decode). nil: gone or not an image.
  public static func pixelSize(_ path: String) -> CGSize? {
    if let v = box.sizes.object(forKey: path as NSString) { return v.sizeValue }
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double else { return nil }
    let size = CGSize(width: w, height: h)
    box.sizes.setObject(NSValue(size: size), forKey: path as NSString)
    return size
  }

  public static func cached(_ path: String, max: Int) -> NSImage? { box.cache.object(forKey: "\(path)@\(max)" as NSString) }

  // A thumbnail whose longest side is at most `max` pixels, sized in points for a 2x display (Retina): drawn in a
  // tile, it is never upscaled.
  public static func thumbnail(_ path: String, max: Int) async -> NSImage? {
    let key = "\(path)@\(max)" as NSString
    if let i = box.cache.object(forKey: key) { return i }
    let made: NSImage? = await Task.detached(priority: .userInitiated) {
      guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
      let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                   kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: max]
      guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
      return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }.value
    if let made { box.cache.setObject(made, forKey: key, cost: Int(made.size.width * made.size.height * 4)) }
    return made
  }

  // The whole screenshot, for the viewer and the pasteboard.
  public static func full(_ path: String) async -> NSImage? {
    let key = "\(path)@full" as NSString
    if let i = box.cache.object(forKey: key) { return i }
    let made: NSImage? = await Task.detached(priority: .userInitiated) {
      guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
            let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
      return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }.value
    if let made { box.cache.setObject(made, forKey: key, cost: Int(made.size.width * made.size.height * 4)) }
    return made
  }

  // ⌘C: the image itself on the pasteboard (pastes into Slack, Notion, a PR), with its file for Finder.
  @discardableResult
  public static func copy(_ path: String) -> Bool {
    guard let image = NSImage(contentsOfFile: path) else { return false }
    let pb = NSPasteboard.general
    pb.clearContents()
    return pb.writeObjects([image, URL(fileURLWithPath: path) as NSURL])
  }
}
