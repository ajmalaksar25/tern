// Made-up files for tests/everyday.py: Fixtures clip out.mov, Fixtures table out.pdf,
// Fixtures seen <process id> (how much of its front window is red).
import AVFoundation
import AppKit
import ScreenCaptureKit

func clip(_ path: String) {
    // 20 s at 30 fps: moving grey, a zebra from 5 to 7 s, red from 12.0 to 12.97 s, words from 15 to 17 s, black from 18 to 19 s.
    let url = URL(fileURLWithPath: path)
    let zebra = NSImage(contentsOfFile: "/Library/User Pictures/Animals/Zebra.heic")!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    let w = try! AVAssetWriter(url: url, fileType: .mov)
    let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
    let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
    w.add(i); w.startWriting(); w.startSession(atSourceTime: .zero)
    for f in 0..<600 {
      while !i.isReadyForMoreMediaData { usleep(2000) }
      var b: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, a.pixelBufferPool!, &b); CVPixelBufferLockBaseAddress(b!, [])
      let c = CGContext(data: CVPixelBufferGetBaseAddress(b!), width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b!), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
      let red = (360..<389).contains(f), black = (540..<570).contains(f)
      c.setFillColor(red ? CGColor(red: 0.9, green: 0.05, blue: 0.05, alpha: 1) : CGColor(gray: black ? 0 : 0.35, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
      if !red, !black { c.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)); c.fill(CGRect(x: f % 600, y: 140, width: 60, height: 60)) }
      if (150..<210).contains(f) { c.draw(zebra, in: CGRect(x: 140, y: 0, width: 360, height: 360)) }
      if (450..<510).contains(f) {
          NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
          ("Thank you for watching" as NSString).draw(at: NSPoint(x: 130, y: 230), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 34), .foregroundColor: NSColor.white])
      }
      CVPixelBufferUnlockBaseAddress(b!, []); a.append(b!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30))
    }
    i.markAsFinished(); let s = DispatchSemaphore(value: 0); w.finishWriting { s.signal() }; s.wait(); guard w.status == .completed else { fatalError("no clip") }
}

func table(_ path: String) {
    // A made-up 4 × 3 table with a heading and a note, as text, not a picture.
    let url = URL(fileURLWithPath: path)
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let c = CGContext(url as CFURL, mediaBox: &box, nil)!
    c.beginPDFPage(nil)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    func put(_ t: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 13) {
        (t as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black])
    }
    put("Quarterly sales", 72, 700, 22)
    let rows = [["Region", "Units", "Revenue"], ["North", "120", "4,310.50"], ["South", "98", "3,275.00"], ["West", "143", "5,018.75"]]
    c.setStrokeColor(.black)
    c.setLineWidth(0.7)
    for (r, row) in rows.enumerated() {
        for (k, cell) in row.enumerated() { put(cell, 80 + CGFloat(k) * 150, 640 - CGFloat(r) * 28) }
        c.stroke(CGRect(x: 72, y: 634 - CGFloat(r) * 28, width: 450, height: 28))
    }
    for k in 1..<3 {
        c.move(to: CGPoint(x: 72 + CGFloat(k) * 150, y: 550))
        c.addLine(to: CGPoint(x: 72 + CGFloat(k) * 150, y: 662))
        c.strokePath()
    }
    put("Figures are made up for a test.", 72, 500, 11)
    c.endPDFPage()
    c.closePDF()
}

func red(_ pid: pid_t) async throws -> Double {
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    guard let window = content.windows.first(where: { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 100 }) else { return -1 }
    let setup = SCStreamConfiguration()
    (setup.width, setup.height) = (64, 64)
    let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: setup)
    var pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
    CGContext(data: &pixels, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        .draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
    return Double(stride(from: 0, to: pixels.count, by: 4).count { pixels[$0] > 150 && pixels[$0 + 1] < 90 && pixels[$0 + 2] < 90 }) / 4096
}

switch CommandLine.arguments[1] {
case "clip": clip(CommandLine.arguments[2])
case "table": table(CommandLine.arguments[2])
default: _ = NSApplication.shared; print(try await red(pid_t(CommandLine.arguments[2])!))
}
