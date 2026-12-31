import Foundation

enum SnapshotMedia {
    static func removingMedia(from snapshot: PageSnapshot) -> PageSnapshot? {
        do {
            let data: Data
            switch snapshot.format {
            case .html:
                data = try strippingMarkup(snapshot.data)
            case .webArchive:
                let plist = try PropertyListSerialization.propertyList(from: snapshot.data, format: nil)
                guard var archive = plist as? [String: Any],
                      let main = archive["WebMainResource"] as? [String: Any],
                      main["WebResourceMIMEType"] as? String == "text/html"
                else { return nil }
                guard try stripArchive(&archive) else {
                    return try replacement(for: snapshot, data: snapshot.data)
                }
                data = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
            }
            return try replacement(for: snapshot, data: data)
        } catch {
            return nil
        }
    }

    private static func replacement(for snapshot: PageSnapshot, data: Data) throws -> PageSnapshot? {
        var interactive = snapshot.interactive
        if let bundle = interactive {
            var resources: [String: OfflinePageResource] = [:]
            for (path, resource) in bundle.resources where !isMedia(resource.mimeType) {
                resources[path] = OfflinePageResource(
                    data: try strippingInlineMedia(resource.data, mimeType: resource.mimeType),
                    mimeType: resource.mimeType
                )
            }
            // All image path mappings point to media, including embedded SVG data URLs.
            if resources != bundle.resources || bundle.imagePaths?.isEmpty == false {
                interactive = resources[bundle.entryPath] == nil ? nil : OfflinePageBundle(
                    entryPath: bundle.entryPath, resources: resources, imagePaths: nil
                )
            }
        }
        guard data != snapshot.data || interactive != snapshot.interactive else { return nil }
        return PageSnapshot(data: data, originalURL: snapshot.originalURL, title: snapshot.title,
                            format: snapshot.format, interactive: interactive, readingMetadata: snapshot.readingMetadata)
    }

    private static func stripArchive(_ archive: inout [String: Any]) throws -> Bool {
        guard var main = archive["WebMainResource"] as? [String: Any],
              let mimeType = main["WebResourceMIMEType"] as? String,
              let data = main["WebResourceData"] as? Data
        else { throw CocoaError(.fileReadCorruptFile) }
        let markup = try strippingInlineMedia(data, mimeType: mimeType)
        var changed = markup != data
        if changed {
            main["WebResourceData"] = markup
            archive["WebMainResource"] = main
        }
        if var resources = archive["WebSubresources"] as? [[String: Any]] {
            let count = resources.count
            resources.removeAll { entry in
                (entry["WebResourceMIMEType"] as? String).map(isMedia) ?? false
            }
            changed = resources.count != count || changed
            for index in resources.indices {
                guard let type = resources[index]["WebResourceMIMEType"] as? String,
                      let bytes = resources[index]["WebResourceData"] as? Data
                else { continue }
                let stripped = try strippingInlineMedia(bytes, mimeType: type)
                if stripped != bytes {
                    resources[index]["WebResourceData"] = stripped
                    changed = true
                }
            }
            archive["WebSubresources"] = resources
        }
        if var frames = archive["WebSubframeArchives"] as? [[String: Any]] {
            let count = frames.count
            frames.removeAll { frame in
                let main = frame["WebMainResource"] as? [String: Any]
                return (main?["WebResourceMIMEType"] as? String).map(isMedia) ?? false
            }
            changed = frames.count != count || changed
            for index in frames.indices {
                changed = try stripArchive(&frames[index]) || changed
            }
            archive["WebSubframeArchives"] = frames
        }
        if let styles = archive[OfflineDocument.generatedStylesKey] as? [String] {
            let stripped = styles.map(removingDataURLs)
            if styles != stripped {
                archive[OfflineDocument.generatedStylesKey] = stripped
                changed = true
            }
        }
        return changed
    }

    private static func mediaType(_ mimeType: String) -> String {
        mimeType.prefix(while: { $0 != ";" }).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isMedia(_ mimeType: String) -> Bool {
        let type = mediaType(mimeType)
        return type.hasPrefix("image/") || type.hasPrefix("video/") || type.hasPrefix("audio/") ||
            ["application/ogg", "application/vnd.apple.mpegurl", "application/x-mpegurl",
             "application/dash+xml"].contains(type)
    }

    private static func strippingInlineMedia(_ data: Data, mimeType: String) throws -> Data {
        switch mediaType(mimeType) {
        case "text/html", "application/xhtml+xml":
            return try strippingMarkup(data)
        case "text/css", "application/javascript", "application/x-javascript", "text/javascript",
             "text/ecmascript", "application/ecmascript", "application/x-ecmascript":
            // A non-UTF-8 stylesheet or script can still be kept if it needs no edits.
            let decoded = String(decoding: data, as: UTF8.self)
            let stripped = removingDataURLs(decoded)
            guard stripped != decoded else { return data }
            guard String(data: data, encoding: .utf8) != nil else { throw CocoaError(.fileReadCorruptFile) }
            return Data(stripped.utf8)
        default:
            return data
        }
    }

    private static func strippingMarkup(_ data: Data) throws -> Data {
        guard let markup = String(data: data, encoding: .utf8),
              !markup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw CocoaError(.fileReadCorruptFile) }
        guard containsDataURLs(markup) else { return data }

        var stripped = markup
        let matches = markupTokens.matches(in: markup, range: NSRange(markup.startIndex..., in: markup))
        for match in matches.reversed() {
            // Consume comments and text-only elements without rewriting examples in their text.
            guard let range = Range(match.range(at: 2), in: markup),
                  let target = Range(match.range(at: 2), in: stripped)
            else { continue }
            let token = String(markup[range])
            let updated = removingDataURLs(token)
            if token != updated { stripped.replaceSubrange(target, with: updated) }
        }
        return stripped == markup ? data : Data(stripped.utf8)
    }

    private static let markupTokens = try! NSRegularExpression(pattern:
        #"(?is)<!--.*?(?:-->|$)|<(textarea|title|xmp)\b(?:"[^"]*"|'[^']*'|[^'">])*+>.*?</\1\s*>|(<(style|script)\b(?:"[^"]*"|'[^']*'|[^'">])*+>.*?</\3\s*>|</?[a-z](?:"[^"]*"|'[^']*'|[^'">])*+>)"#
    )

    private static let mediaDataPrefix =
        #"data:(?:(?:image|audio|video)/[\w.+-]+|application/(?:ogg|(?:vnd\.apple\.|x-)mpegurl|dash\+xml))"#

    private static let dataURLs = try! NSRegularExpression(pattern:
        #"(?i)\b\#(mediaDataPrefix)(?:;[^;,'"`()<>&\s]*+)*,(?:[a-z0-9+/_-]++={0,2}(?=[\s,'"`)<>&]|$)|[^\s'"`()<>&]++)"#
    )

    // Quoted URL attributes and CSS url() can contain spaces, entity references and
    // literal SVG markup. Leave the surrounding quotes and the rest of the tag intact.
    private static let quotedDataURLs = try! NSRegularExpression(pattern:
        #"(?i)((?:\burl\(\s*|\s(?:src|href|xlink:href|poster|background|data)\s*=\s*)")\s*\#(mediaDataPrefix)[^"]*?,[^"]+(")|((?:\burl\(\s*|\s(?:src|href|xlink:href|poster|background|data)\s*=\s*)')\s*\#(mediaDataPrefix)[^']*?,[^']+(')"#
    )

    private static let mediaMarkers = try! NSRegularExpression(pattern: #"(?i)\#(mediaDataPrefix)"#)

    private static func containsDataURLs(_ text: String) -> Bool {
        mediaMarkers.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func removingDataURLs(_ text: String) -> String {
        let quoted = quotedDataURLs.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1$3data:,$2$4"
        )
        return dataURLs.stringByReplacingMatches(in: quoted, range: NSRange(quoted.startIndex..., in: quoted),
                                                 withTemplate: "data:,")
    }
}
