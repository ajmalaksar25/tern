import AVFoundation
import AppKit
import NaturalLanguage
import PDFKit
import UniformTypeIdentifiers
import Vision
import FreefallClient
import FreefallCore

// What someone says can be seen at one moment: a colour that fills the picture,
// words on screen, or a thing Vision knows by name.
struct Sight {
    enum Kind: Equatable { case color(String), words(String), thing([String]) }
    let kind: Kind

    static let colors: [String: (Double, Double, Double) -> Bool] = [
        "red": { h, s, v in (h < 15 || h > 345) && s > 0.4 && v > 0.25 }, "orange": { h, s, v in h >= 15 && h < 45 && s > 0.4 && v > 0.4 },
        "yellow": { h, s, v in h >= 45 && h < 70 && s > 0.35 && v > 0.4 }, "green": { h, s, v in h >= 70 && h < 170 && s > 0.25 && v > 0.15 },
        "blue": { h, s, v in h >= 170 && h < 260 && s > 0.3 && v > 0.15 }, "purple": { h, s, v in h >= 260 && h < 300 && s > 0.25 && v > 0.15 },
        "pink": { h, s, v in h >= 300 && h <= 345 && s > 0.2 && v > 0.4 }, "black": { _, _, v in v < 0.12 },
        "white": { _, s, v in v > 0.88 && s < 0.12 }, "grey": { _, s, v in s < 0.12 && v >= 0.12 && v <= 0.88 }
    ]

    init?(_ phrase: String) {
        func first(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let hit = regex.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)), let range = Range(hit.range(at: 1), in: phrase) else { return nil }
            return String(phrase[range])
        }
        let names = Self.colors.keys.joined(separator: "|") + "|gray"
        // "Turns red" and "the red frame" are about the whole picture. "The red car" is not.
        if let color = first(#"\b(?:turns?|goes|is|becomes?|gets?|fades? to|cuts? to|all|fully|completely)\s+(?:\w+\s+)?(\#(names))\b"#)
            ?? first(#"\b(\#(names))\s+(?:frame|screen|picture|image|shot)\b"#) ?? first(#"^\W*(\#(names))\W*$"#) {
            kind = .color(color.lowercased() == "gray" ? "grey" : color.lowercased())
        } else if let words = first(#"[“"'‘](.+?)[”"'’](?:\W|$)"#) ?? first(#"\b(?:says?|reads|titled)\s+(.+?)[.?!]*$"#) {
            kind = .words(words)
        } else {
            let known = Set(ClassifyImageRequest().supportedIdentifiers)
            // Only nouns: "you can see a beach" has no can in it.
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = phrase
            let nouns = tagger.tags(in: phrase.startIndex..<phrase.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitPunctuation, .omitWhitespace])
                .filter { $0.0 == .noun }.map { phrase[$0.1].lowercased() }
            let said = Set(nouns.flatMap { [$0, $0.hasSuffix("s") ? String($0.dropLast()) : $0] })
                .subtracting(["screen", "video", "frame", "scene", "picture", "image", "shot", "moment", "part"])
            let things = known.filter { !said.isDisjoint(with: $0.split(separator: "_").map(String.init)) }
            if !things.isEmpty { kind = .thing(things.sorted()) }
            // "Shows Thank you" names nothing to look for, so those are the words.
            else if let words = first(#"\b(?:shows?|displays?|words?|title|text)\s+(.+?)[.?!]*$"#) { kind = .words(words) }
            else { return nil }
        }
    }

    // Reading words needs a sharper picture than telling colours apart.
    var size: CGFloat { if case .words = kind { 1280 } else { 320 } }

    func matches(_ image: CGImage) async throws -> Bool {
        switch kind {
        case .color(let name):
            let side = 24
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            guard let test = Self.colors[name], let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            let hits = stride(from: 0, to: pixels.count, by: 4).count { i in
                let (r, g, b) = (Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
                let high = max(r, g, b), span = high - min(r, g, b)
                var hue = 0.0
                if span > 0 { hue = high == r ? (g - b) / span : high == g ? (b - r) / span + 2 : (r - g) / span + 4 }
                return test((hue * 60 + 360).truncatingRemainder(dividingBy: 360), high == 0 ? 0 : span / high, high)
            }
            return Double(hits) >= Double(side * side) * 0.6
        case .words(let words):
            // The quick reader runs words together. It only tells whether there is any text to read well.
            let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            guard try !Screen.read(image, in: whole).isEmpty else { return false }
            let seen = try Screen.read(image, in: whole, carefully: true).map(\.0).joined(separator: " ")
            func plain(_ text: String) -> String { text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") }
            return " \(plain(seen)) ".contains(" \(plain(words)) ")
        case .thing(let names):
            return try await ClassifyImageRequest().perform(on: image).contains { names.contains($0.identifier) && $0.confidence > 0.35 }
        }
    }

    // The first time it comes into view. A long video is looked at about 600 times.
    func time(in video: AVURLAsset) async throws -> Double? {
        let length = try await video.load(.duration).seconds
        guard length > 0 else { return nil }
        let frames = AVAssetImageGenerator(asset: video)
        frames.appliesPreferredTrackTransform = true
        frames.maximumSize = CGSize(width: size, height: size)
        func at(_ time: Double) async throws -> Bool {
            try Task.checkCancellation()
            guard let image = try? await frames.image(at: CMTime(seconds: time, preferredTimescale: 600)).image else { return false }
            return try await matches(image)
        }
        let step = max(0.25, length / 600)
        frames.requestedTimeToleranceBefore = CMTime(seconds: step / 3, preferredTimescale: 600)
        frames.requestedTimeToleranceAfter = frames.requestedTimeToleranceBefore
        var before: Double?, whole: Double?, time = 0.0
        while time < length {
            if try await at(time) {
                if let before {
                    // Close in on the exact frame.
                    frames.requestedTimeToleranceBefore = .zero
                    frames.requestedTimeToleranceAfter = .zero
                    var out = before, inside = time
                    while inside - out > 1 / 60 { let middle = (out + inside) / 2; if try await at(middle) { inside = middle } else { out = middle } }
                    // A player may round down to the frame before.
                    return try await at(inside + 0.05) ? inside + 0.05 : inside
                }
                whole = whole ?? time
            } else { before = time }
            time += step
        }
        return whole
    }
}

// Rows and cells of the largest table in a PDF or a picture.
enum Table {
    static func read(_ url: URL) async throws -> [[String]] {
        var best = [[String]]()
        func consider(_ image: CGImage, _ text: (CGRect) -> String?) async throws {
            for table in try await RecognizeDocumentsRequest().perform(on: image).flatMap(\.document.tables) {
                let rows = table.rows.map { row in
                    row.map { cell in
                        let read = cell.content.text.transcript.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                        return read.isEmpty ? "" : text(cell.content.boundingRegion.boundingBox.cgRect) ?? read
                    }
                }
                if rows.joined().count > best.joined().count { best = rows }
            }
        }
        if let pdf = PDFDocument(url: url) {
            for index in 0..<pdf.pageCount {
                try Task.checkCancellation()
                guard let page = pdf.page(at: index) else { continue }
                let box = page.bounds(for: .cropBox)
                guard let image = page.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2), for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
                // The document's own characters beat reading them off a picture.
                try await consider(image) { area in
                    let spot = CGRect(x: box.minX + area.minX * box.width, y: box.minY + area.minY * box.height, width: area.width * box.width, height: area.height * box.height)
                    let own = page.selection(for: spot.insetBy(dx: -1, dy: -1))?.string?.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
                    return own?.isEmpty == false ? own : nil
                }
            }
        } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            try await consider(image) { _ in nil }
        } else { throw Problem("\(url.lastPathComponent) isn’t a PDF or a picture.") }
        guard !best.isEmpty else { throw Problem("No table found in \(url.lastPathComponent).") }
        return best
    }
}

extension Desktop {
    // The video in the window in front, if it shows one from this Mac.
    var video: URL? {
        guard let file = (screen.window?.attr("AXDocument") as? String).flatMap(URL.init(string:)), file.isFileURL,
              UTType(filenameExtension: file.pathExtension)?.conforms(to: .audiovisualContent) == true else { return nil }
        return file
    }
}

extension Agent {
    // Go to a moment of the video in front. Any player that names its file and
    // has a timeline will do.
    func moment(_ what: String, _ goal: String) async throws -> String {
        if desk.mode == .dryRun { return "Would look through the video for \(what)" }
        _ = try await desk.observe()
        let deadline = ContinuousClock.now + desk.patience
        func video() -> (URL, AXNode)? {
            guard let file = desk.video, let slider = desk.screen.window.flatMap(Self.timeline) else { return nil }
            return (file, slider)
        }
        var found = video()
        while found == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            _ = try await desk.observe()
            found = video()
        }
        // Not a video after all. Work from the screen.
        guard let (file, slider) = found else { return try await reason(goal) }
        guard let sight = Sight(what) else { throw Problem("I can look for a colour, words on screen or a common thing such as a dog. What does that moment show?") }
        report("Looking through \(file.lastPathComponent)")
        let asset = AVURLAsset(url: file)
        guard let time = try await sight.time(in: asset) else { throw Problem("I didn’t see that in \(file.lastPathComponent).") }
        func number(_ key: String) -> Double? { (slider.attr(key) as? NSNumber)?.doubleValue }
        let length = try await asset.load(.duration).seconds, low = number(kAXMinValueAttribute) ?? 0, high = number(kAXMaxValueAttribute) ?? length
        let place = low + time / length * (high - low), near = 0.1 / length * (high - low)
        // A frame can only be shown while the video stands still.
        let first = number(kAXValueAttribute)
        try await Task.sleep(for: .milliseconds(150))
        if number(kAXValueAttribute) != first { _ = try await desk.perform(.press(keys: ["space"])) }
        guard AXUIElementSetAttributeValue(slider.element, kAXValueAttribute as CFString, place as CFNumber) == .success else { throw Problem("This player didn’t let me move its timeline.") }
        try await Task.sleep(for: .milliseconds(300))
        guard let now = number(kAXValueAttribute), abs(now - place) <= near else { throw Problem("The video didn’t stop at that moment.") }
        desk.answered = true
        return "At \(Duration.seconds(time).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: 1)))) in \(file.lastPathComponent)"
    }

    // The widest slider with a range. Volume is a slider too, but a short one.
    private static func timeline(_ window: AXNode) -> AXNode? {
        var todo = [window], best: AXNode?, seen = 0
        while let node = todo.popLast(), seen < 2000 {
            seen += 1
            if node.role == "AXSlider", node.attr(kAXMaxValueAttribute) is NSNumber, (node.frame?.width ?? 0) > (best?.frame?.width ?? 0) { best = node }
            todo += node.children
        }
        return best
    }

    func table(_ name: String) async throws -> String {
        let file = try desk.folders.file(name)
        // macOS prepares its document reader the first time, which can take half a minute.
        report("Reading the table in \(file.lastPathComponent)")
        let rows = try await Table.read(file)
        let size = "\(rows.count) × \(rows.map(\.count).max() ?? 0) table from \(file.lastPathComponent)"
        if desk.mode == .dryRun { return "Would paste the " + size }
        let text = rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        guard try await paste(text) != nil else { throw Problem("There is nowhere to paste the table here. Click a cell first.") }
        return "Pasted the \(size)\n\(text)"
    }
}
