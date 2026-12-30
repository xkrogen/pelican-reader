import Foundation
import ImageIO
import libxml2
import UniformTypeIdentifiers

enum NewsletterOfflineImages {
    typealias Download = @Sendable (URL) async -> OfflinePageResource?

    static let imageLimit = 5_000_000
    static let gifLimit = 24_000_000
    private static let totalLimit = 40_000_000
    private static let requestLimit = 32
    private static let referenceLimit = 512
    private static let batchSize = 4
    private static let backgroundURL = try! NSRegularExpression(
        pattern: #"(?i)\bbackground(?:-image)?\s*:[^;{}]*?\burl\(\s*(?:"([^"]*)"|'([^']*)'|([^\s)]*))\s*\)"#
    )
    private static let smallImage = try! NSRegularExpression(
        pattern: #"(?i)(?:^|;)\s*(?:width|height)\s*:\s*[01](?:px)?\s*(?:!important\s*)?(?:;|$)"#
    )
    private static let hiddenImage = try! NSRegularExpression(
        pattern: #"(?i)(?:^|;)\s*(?:display\s*:\s*none\b|visibility\s*:\s*hidden\b)"#
    )

    // Responsive email templates often default to display:none inline and enable
    // individual mobile table rows via an !important rule in the message head.
    private static let mobileDisplay = try! NSRegularExpression(
        pattern: #"(?i)\.([a-z0-9_-]+)\s*\{[^{}]*?\bdisplay\s*:\s*(?:table-row|table-cell|block|inline-block|flex)\s*!important"#
    )

    private struct ImageReference {
        let choices: [URL]
        let allowsDownload: Bool
        let replace: (String) -> Void
    }

    /// Rewrite captured references to the local archive. The source markup is parsed without loading
    /// subresources. The renderer still applies the same offline content policy to every reference.
    static func capture(
        in snapshot: PageSnapshot, download: @escaping Download = NewsletterImageRequest.download,
        checkActive: @MainActor () throws -> Void = {}
    ) async throws -> PageSnapshot {
        guard snapshot.format == .html, snapshot.data.count <= 4_010_000,
              let document = parse(snapshot.data) else { return snapshot }
        defer { xmlFreeDoc(document) }

        let (references, removedTrackers) = references(in: xmlDocGetRootElement(document))
        let visible = references.filter(\.allowsDownload)
        var candidates: [URL] = []
        var seen = Set<URL>()
        // Give each image its first choice before trying alternate responsive versions.
        for index in 0..<3 {
            for reference in visible where reference.choices.indices.contains(index) {
                let url = reference.choices[index]
                if seen.insert(url).inserted { candidates.append(url) }
                if candidates.count == requestLimit { break }
            }
            if candidates.count == requestLimit { break }
        }

        var saved: [URL: (address: String, image: OfflinePageResource)] = [:]
        var attempted = Set<URL>()
        var remaining = totalLimit
        let deadline = ContinuousClock.now + .seconds(15)
        while !candidates.isEmpty, remaining > 0, ContinuousClock.now < deadline {
            try await checkActive()
            try Task.checkCancellation()
            // An already usable preferred source removes the need to request fallbacks.
            let needed = Set(visible.compactMap { reference -> URL? in
                for url in reference.choices {
                    if saved[url] != nil { return nil }
                    if !attempted.contains(url) { return url }
                }
                return nil
            })
            let batch = Array(candidates.lazy.filter { needed.contains($0) }.prefix(batchSize))
            if batch.isEmpty { break }
            let results = await withTaskGroup(of: (URL?, OfflinePageResource?).self) { group in
                for url in batch {
                    group.addTask { (url, await download(url).flatMap(validated)) }
                }
                group.addTask {
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    return (nil, nil)
                }
                var results: [URL: OfflinePageResource] = [:]
                for _ in batch {
                    guard let (url, image) = await group.next(), let url else { break }
                    results[url] = image
                }
                group.cancelAll()
                return results
            }
            for url in batch {
                attempted.insert(url)
                guard let image = results[url], image.data.count <= remaining else { continue }
                remaining -= image.data.count
                let address = "https://example.invalid/newsletter-assets/\(saved.count)"
                saved[url] = (address, image)
            }
            candidates.removeAll { attempted.contains($0) }
        }
        try await checkActive()
        try Task.checkCancellation()
        guard !saved.isEmpty || removedTrackers else { return snapshot }
        for reference in references {
            if let address = reference.choices.lazy.compactMap({ saved[$0]?.address }).first {
                reference.replace(address)
            }
        }
        return try archive(document, resources: Array(saved.values), original: snapshot)
    }

    private static func references(in root: xmlNodePtr?) -> ([ImageReference], Bool) {
        var references: [ImageReference] = []
        var mobileClasses = Set<String>()
        var removedTrackers = false
        var pending = root.map { [($0, false)] } ?? []
        while let (current, suppressed) = pending.popLast() {
            if let sibling = current.pointee.next { pending.append((sibling, suppressed)) }
            guard current.pointee.type == XML_ELEMENT_NODE,
                  let rawName = current.pointee.name else { continue }
            let name = String(cString: rawName)
            let style = property(current, "style")
            let tiny = isTiny(property(current, "width")) || isTiny(property(current, "height")) || matches(smallImage, style)
            if name == "style", let css = nodeContent(current) {
                for match in mobileDisplay.matches(in: css, range: NSRange(css.startIndex..., in: css)) {
                    if let range = Range(match.range(at: 1), in: css) { mobileClasses.insert(String(css[range])) }
                }
            }
            let responsive = property(current, "class")?.split(whereSeparator: \.isWhitespace)
                .contains { mobileClasses.contains(String($0)) } == true
            let hidden = property(current, "hidden") != nil || (matches(hiddenImage, style) && !responsive)
            if name == "img", let source = property(current, "src"),
               NewsletterImageRequest.isTracker(source) || tiny && isRemoteImage(source) {
                // Remove the tag so a blocked ad or pixel cannot leave a broken-image glyph.
                xmlUnlinkNode(current)
                xmlFreeNode(current)
                removedTrackers = true
                continue
            }
            let canCapture = !suppressed && !hidden &&
                !["script", "template", "iframe", "object", "svg", "noscript"].contains(name)
            if let child = current.pointee.children { pending.append((child, !canCapture)) }
            guard !tiny, references.count < referenceLimit else { continue }

            if name == "img" || (name == "source" && belongsToPicture(current)) {
                let source = property(current, "src")
                if !hasLocalImage(source) {
                    let srcset = property(current, "srcset") ?? property(current, "data-srcset")
                    let lazy = ["data-src", "data-original", "data-lazy-src"].map { property(current, $0) }
                    let urls = choices(lazy + [source], srcset: srcset)
                    if !urls.isEmpty {
                        // Localize a hidden desktop or mobile copy too when the visible copy
                        // already downloaded the same asset. Hidden nodes don't initiate requests.
                        references.append(ImageReference(choices: urls, allowsDownload: canCapture) { address in
                            if name == "img" { xmlSetProp(current, "src", address) }
                            if name == "source" || srcset != nil { xmlSetProp(current, "srcset", address) }
                        })
                    }
                }
            }
            guard canCapture else { continue }
            if ["table", "td", "th", "body"].contains(name),
               let background = property(current, "background"), let url = NewsletterImageRequest.eligible(background) {
                references.append(ImageReference(choices: [url], allowsDownload: true) { xmlSetProp(current, "background", $0) })
            }
            if let style {
                collectBackgrounds(style, references: &references, read: { property(current, "style") }) {
                    xmlSetProp(current, "style", $0)
                }
            }
            if name == "style", let style = nodeContent(current) {
                collectBackgrounds(style, references: &references, read: { nodeContent(current) }) {
                    if let child = current.pointee.children, child.pointee.next == nil {
                        xmlNodeSetContent(child, $0)
                    }
                }
            }
        }
        return (references, removedTrackers)
    }

    private static func isRemoteImage(_ source: String) -> Bool {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.hasPrefix("https:") || value.hasPrefix("http:") || value.hasPrefix("//")
    }

    private static func collectBackgrounds(
        _ style: String, references: inout [ImageReference], read: @escaping () -> String?, write: @escaping (String) -> Void
    ) {
        guard style.utf8.count <= 32_768 else { return }
        var seen = Set<String>()
        backgroundURL.enumerateMatches(in: style, range: NSRange(style.startIndex..., in: style)) { match, _, stop in
            guard references.count < referenceLimit, seen.count < 16 else {
                stop.pointee = true
                return
            }
            guard let match, let range = (1...3).compactMap({ Range(match.range(at: $0), in: style) }).first else { return }
            let original = String(style[range])
            guard seen.insert(original).inserted, let url = NewsletterImageRequest.eligible(original) else { return }
            references.append(ImageReference(choices: [url], allowsDownload: true) { address in
                if let value = read() { write(value.replacingOccurrences(of: original, with: address)) }
            })
        }
    }

    private static func choices(_ sources: [String?], srcset: String?) -> [URL] {
        var seen = Set<URL>()
        let variants = (srcset ?? "").split(separator: ",").prefix(20).compactMap { candidate -> (String, Int)? in
            let fields = candidate.split(whereSeparator: \.isWhitespace)
            guard let url = fields.first else { return nil }
            let descriptor = fields.dropFirst().first ?? ""
            let width = descriptor.last == "w" ? Int(descriptor.dropLast()) :
                (descriptor.last == "x" ? Int(descriptor.dropLast()).map { min(max($0, 0), 10) * 600 } : nil)
            return (String(url), width ?? 600)
        }.sorted { abs(Double($0.1) - 1000) < abs(Double($1.1) - 1000) }
        return (sources.compactMap { $0 } + variants.map(\.0)).compactMap(NewsletterImageRequest.eligible)
            .filter { seen.insert($0).inserted }.prefix(3).map { $0 }
    }

    private static func property(_ node: xmlNodePtr, _ attribute: String) -> String? {
        guard let value = xmlGetProp(node, attribute) else { return nil }
        defer { xmlFree(value) }
        return String(cString: value)
    }

    private static func nodeContent(_ node: xmlNodePtr) -> String? {
        guard let value = xmlNodeGetContent(node) else { return nil }
        defer { xmlFree(value) }
        return String(cString: value)
    }

    private static func isTiny(_ value: String?) -> Bool {
        guard let value, let number = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return (0...1).contains(number)
    }

    private static func matches(_ expression: NSRegularExpression, _ style: String?) -> Bool {
        guard let style else { return false }
        return expression.firstMatch(in: style, range: NSRange(style.startIndex..., in: style)) != nil
    }

    private static func belongsToPicture(_ node: xmlNodePtr) -> Bool {
        // The HTML4 parser can nest unclosed <source> elements under each other.
        var ancestor = node.pointee.parent
        while let element = ancestor, let name = element.pointee.name {
            switch String(cString: name) {
            case "picture": return true
            case "source": ancestor = element.pointee.parent
            default: return false
            }
        }
        return false
    }

    private static func hasLocalImage(_ source: String?) -> Bool {
        guard let source else { return false }
        if source.lowercased().hasPrefix("cid:") { return true }
        guard source.lowercased().hasPrefix("data:"), let separator = source.firstIndex(of: ",") else { return false }
        // Small base64 placeholders used by lazy loaders should not hide a real remote image.
        guard source.utf8.count <= 512 else { return true }
        guard source[..<separator].lowercased().hasSuffix(";base64"),
              let data = Data(base64Encoded: String(source[source.index(after: separator)...])) else { return true }
        return validated(OfflinePageResource(data: data, mimeType: "")) != nil
    }

    private static func parse(_ html: Data, encoding: String = "UTF-8") -> htmlDocPtr? {
        guard let count = Int32(exactly: html.count) else { return nil }
        return html.withUnsafeBytes { bytes in
            htmlReadMemory(bytes.baseAddress?.assumingMemoryBound(to: CChar.self), count, nil, encoding,
                           Int32(HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue))
        }
    }

    static func readableText(in html: String) -> String? {
        readableText(in: Data(html.utf8), encoding: "UTF-8", byteLimit: 250_000, separatesInlineText: true)
    }

    static func readableText(in html: Data, encoding: String = "UTF-8") -> String? {
        readableText(in: html, encoding: encoding, byteLimit: nil, separatesInlineText: false)
    }

    private static let noncontentElements: Set<String> = ["head", "script", "style", "template", "svg"]
    private static let textBoundaryElements: Set<String> = [
        "address", "article", "aside", "blockquote", "br", "caption", "center", "dd", "details",
        "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form",
        "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr", "legend", "li", "main",
        "menu", "nav", "ol", "p", "pre", "search", "section", "summary", "table", "tbody", "td",
        "tfoot", "th", "thead", "tr", "ul"
    ]

    private enum TextStep {
        case node(xmlNodePtr)
        case boundary
    }

    private static func readableText(in html: Data, encoding: String, byteLimit: Int?,
                                     separatesInlineText: Bool) -> String? {
        guard !Task.isCancelled, let document = parse(html, encoding: encoding) else { return nil }
        defer { xmlFreeDoc(document) }
        var pending = [xmlDocGetRootElement(document)].compactMap { $0 }.map(TextStep.node)
        var text = ""
        while let step = pending.popLast() {
            if Task.isCancelled { return nil }
            if let byteLimit, text.utf8.count >= byteLimit { break }
            guard case let .node(node) = step else {
                text.append(" ")
                continue
            }
            if let sibling = node.pointee.next { pending.append(.node(sibling)) }
            if node.pointee.type == XML_TEXT_NODE, let content = nodeContent(node) {
                if separatesInlineText { text.append(" ") }
                text.append(content)
            } else if node.pointee.type == XML_ELEMENT_NODE, let name = node.pointee.name {
                let element = String(cString: name)
                guard !noncontentElements.contains(element), property(node, "hidden") == nil else { continue }
                let boundary = !separatesInlineText && textBoundaryElements.contains(element)
                if boundary { text.append(" ") }
                if let child = node.pointee.children {
                    if boundary { pending.append(.boundary) }
                    pending.append(.node(child))
                }
            }
        }
        return text
    }

    static func validated(_ image: OfflinePageResource) -> OfflinePageResource? {
        guard image.data.count <= gifLimit,
              let source = CGImageSourceCreateWithData(image.data as CFData, nil),
              let type = CGImageSourceGetType(source), let mime = UTType(type as String)?.preferredMIMEType,
              ["image/jpeg", "image/png", "image/gif", "image/webp", "image/avif", "image/heic"].contains(mime),
              mime == "image/gif" || image.data.count <= imageLimit,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (2...8192).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (2...8192).contains(height),
              width * height <= 25_000_000
        else { return nil }
        return OfflinePageResource(data: image.data, mimeType: mime)
    }

    private static func archive(
        _ document: htmlDocPtr, resources: [(address: String, image: OfflinePageResource)], original: PageSnapshot
    ) throws -> PageSnapshot {
        var bytes: UnsafeMutablePointer<xmlChar>?
        var count: Int32 = 0
        htmlDocDumpMemoryFormat(document, &bytes, &count, 0)
        guard let bytes else { return original }
        defer { xmlFree(bytes) }
        guard count > 0 else { return original }
        let archive: [String: Any] = [
            "WebMainResource": [
                "WebResourceURL": original.originalURL.absoluteString, "WebResourceMIMEType": "text/html",
                "WebResourceTextEncodingName": "UTF-8", "WebResourceData": Data(bytes: bytes, count: Int(count))
            ],
            "WebSubresources": resources.map { resource in
                ["WebResourceURL": resource.address, "WebResourceMIMEType": resource.image.mimeType,
                 "WebResourceData": resource.image.data] as [String: Any]
            }
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
        return PageSnapshot(data: data, originalURL: original.originalURL, title: original.title, format: .webArchive,
                            readingMetadata: original.readingMetadata)
    }
}
