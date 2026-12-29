import SwiftUI
import libxml2

struct LinkPreviewHeader: View {
    let url: URL
    let savedTitle: String?
    let headline: String?
    let isOnline: Bool
    var liveTitle: String? = nil
    let onResolve: (URL) -> Void
    @State private var fetchedTitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = liveTitle ?? savedTitle ?? fetchedTitle ?? headline {
                Text(verbatim: title).font(.headline).lineLimit(2)
                    .accessibilityIdentifier("link-preview-title")
            }
            Text(Self.address(url))
                .font(.subheadline)
                .lineLimit(3)
                .accessibilityLabel(url.absoluteString)
        }
        .task(id: isOnline) {
            guard isOnline, liveTitle == nil, savedTitle == nil, fetchedTitle == nil,
                  let page = await NewsletterImageRequest.pageHeadResponse(
                    url, allowLocalFixture: true, allowArticleRedirects: true
                  ), !Task.isCancelled else { return }
            fetchedTitle = Self.title(page.data)
            onResolve(page.url)
        }
    }

    static func address(_ url: URL) -> AttributedString {
        let text = url.absoluteString
        var result = AttributedString(text)
        result.foregroundColor = .secondary
        if let parts = URLComponents(string: text), let host = parts.rangeOfHost,
           let range = Range(host, in: result) {
            result[range].foregroundColor = .primary
            result[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return result
    }

    // Parse markup without executing scripts or loading styles, frames or images.
    static func title(_ data: Data) -> String? {
        guard data.count <= 131072, let document = data.withUnsafeBytes({ bytes in
            htmlReadMemory(bytes.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(bytes.count), nil, "UTF-8",
                Int32(HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue))
        }) else { return nil }
        defer { xmlFreeDoc(document) }
        guard let context = xmlXPathNewContext(document) else { return nil }
        defer { xmlXPathFreeContext(context) }
        guard let value = xmlXPathEvalExpression("string(/html/head/title)", context) else { return nil }
        defer { xmlXPathFreeObject(value) }
        guard let contents = value.pointee.stringval else { return nil }
        let title = String(cString: contents).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? nil : String(title.prefix(240))
    }
}
