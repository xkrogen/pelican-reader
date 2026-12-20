import WebKit

struct OfflineDocument {
    static let generatedStylesKey = "PelicanGeneratedStyles"

    struct Resource {
        let data: Data
        let mimeType: String
        let encoding: String?
    }

    let markup: String
    let originalURL: URL
    let resources: [String: Resource]
    private let generatedStyles: [String]
    var hasGeneratedStyles: Bool { !generatedStyles.isEmpty }

    init(snapshot: PageSnapshot) throws {
        originalURL = snapshot.originalURL
        let html: Data
        switch snapshot.format {
        case .html:
            html = snapshot.data
            resources = [:]
            generatedStyles = []
        case .webArchive:
            let archive = try PropertyListSerialization.propertyList(from: snapshot.data, options: [], format: nil)
            guard let archive = archive as? [String: Any],
                  let main = archive["WebMainResource"] as? [String: Any],
                  let data = main["WebResourceData"] as? Data,
                  main["WebResourceMIMEType"] as? String == "text/html"
            else { throw CocoaError(.fileReadCorruptFile) }
            html = data
            generatedStyles = archive[Self.generatedStylesKey] as? [String] ?? []
            var captured: [String: Resource] = [:]
            for entry in archive["WebSubresources"] as? [[String: Any]] ?? [] {
                guard let address = entry["WebResourceURL"] as? String, let url = URL(string: address),
                      let key = Self.resourceKey(url), let data = entry["WebResourceData"] as? Data,
                      !data.isEmpty, let mimeType = entry["WebResourceMIMEType"] as? String
                else { continue }
                captured[key] = Resource(
                    data: data,
                    mimeType: mimeType,
                    encoding: entry["WebResourceTextEncodingName"] as? String
                )
            }
            resources = captured
        }
        guard let markup = String(data: html, encoding: .utf8),
              !markup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw CocoaError(.fileReadCorruptFile) }
        self.markup = markup
    }

    // WebKit serializes inline style text but omits CSSOM rules added to empty
    // style elements. Read those rules without changing the publisher's live DOM.
    @MainActor
    static func captureGeneratedStyles(in webView: WKWebView) async throws -> [String] {
        let result = try await webView.callAsyncJavaScript(
            """
            let remaining = 1024 * 1024;
            const styles = Array.from(document.querySelectorAll("style"), style => {
                if (remaining <= 0 || style.textContent.trim() || !style.sheet || style.sheet.disabled) return "";
                const rules = [];
                let size = 0;
                for (const rule of style.sheet.cssRules) {
                    const text = rule.cssText;
                    size += text.length + 1;
                    if (size > remaining) return "";
                    rules.push(text);
                }
                remaining -= size;
                return rules.join("\\n");
            });
            return styles.some(Boolean) ? styles : [];
            """,
            arguments: [:],
            in: nil,
            contentWorld: .defaultClient
        )
        return result as? [String] ?? []
    }

    static func resourceKey(_ url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, let scheme = components.scheme?.lowercased()
        else { return nil }
        switch scheme {
        case "http", "pelican-http":
            components.scheme = "pelican-http"
            if components.port == 80 { components.port = nil }
        case "https", "pelican-https":
            components.scheme = "pelican-https"
            if components.port == 443 { components.port = nil }
        default:
            return nil
        }
        components.host = host.lowercased()
        components.fragment = nil
        if components.percentEncodedPath.isEmpty { components.percentEncodedPath = "/" }
        return components.string
    }

    // Parse outside the displayed document. Missing archive entries keep a local
    // URL and fail in the scheme handler. The content rules are installed before
    // this script runs and also cover unsupported resource syntax.
    @MainActor
    func prepare(in webView: WKWebView) async throws -> (Data, [String: Resource]) {
        let styleSources = resources.compactMapValues { resource -> String? in
            guard resource.mimeType == "text/css" else { return nil }
            return String(data: resource.data, encoding: .utf8)
        }
        let result = try await webView.callAsyncJavaScript(
            Self.prepareMarkup,
            arguments: ["source": markup, "originalURL": originalURL.absoluteString, "stylesheets": styleSources,
                        "generatedStyles": generatedStyles,
                        "policy": OfflineReplayResources.contentSecurityPolicy,
                        "videos": resources.filter { $0.value.mimeType == "video/mp4" }.map(\.key)],
            in: nil,
            contentWorld: .defaultClient
        )
        guard let result = result as? [String: Any],
              let prepared = result["markup"] as? String,
              let styles = result["stylesheets"] as? [String: String]
        else { throw CocoaError(.fileReadCorruptFile) }
        var local = resources
        for (key, stylesheet) in styles {
            local[key] = Resource(data: Data(stylesheet.utf8), mimeType: "text/css", encoding: "UTF-8")
        }
        return (Data(prepared.utf8), local)
    }

    private static let prepareMarkup = #"""
        function webURL(value, base) {
            try {
                const url = new URL(value, base);
                return url.protocol === "http:" || url.protocol === "https:" ? url.href : null;
            } catch { return null; }
        }

        function localURL(value, base) {
            if (!value || value.startsWith("#") || value.startsWith("data:")) return value;
            return webURL(value, base)?.replace(/^https?:/, scheme => "pelican-" + scheme) ?? "";
        }

        function localCSS(css, base) {
            return css.replace(/\burl\(\s*(?:"([^"]*)"|'([^']*)'|([^\s)]*))\s*\)/gi,
                (_, quoted, apostrophes, bare) =>
                    "url(" + JSON.stringify(localURL(quoted ?? apostrophes ?? bare, base)) + ")")
                .replace(/(@import\s+)(?:"([^"]*)"|'([^']*)')/gi,
                    (_, prefix, quoted, apostrophes) =>
                        prefix + JSON.stringify(localURL(quoted ?? apostrophes, base)));
        }

        const doc = new DOMParser().parseFromString(source, "text/html");
        const documentBase = doc.querySelector("base[href]")?.getAttribute("href");
        const base = webURL(documentBase || originalURL, originalURL) || originalURL;
        // A persistent promotional dock has no dismiss handler in script-free replay.
        doc.querySelectorAll('[data-testid="onsite-messaging-unit-dock"]').forEach(el => el.remove());
        const inlineStyles = doc.querySelectorAll("style");
        doc.querySelectorAll("base, script, iframe, frame, frameset, object, embed, portal, applet, template")
            .forEach(element => element.remove());
        doc.querySelectorAll("meta").forEach(meta => {
            if (!meta.hasAttribute("charset") && meta.getAttribute("name")?.toLowerCase() !== "viewport")
                meta.remove();
            else
                meta.removeAttribute("http-equiv");
        });
        doc.querySelectorAll("link").forEach(link => {
            if (link.getAttribute("rel")?.trim().toLowerCase() !== "stylesheet") link.remove();
        });

        for (const element of doc.querySelectorAll("*")) {
            for (const attribute of Array.from(element.attributes)) {
                const name = attribute.name.toLowerCase();
                const value = attribute.value.trim();
                if (name.startsWith("on") || ["action", "formaction", "ping", "target", "download",
                    "autofocus", "autoplay", "integrity", "crossorigin", "srcdoc"].includes(name)) {
                    element.removeAttributeNode(attribute);
                } else if (name === "style") {
                    attribute.value = localCSS(value, base);
                } else if (name === "srcset") {
                    // Relative candidates resolve through the new base. Replace absolute
                    // candidates without splitting the internal comma of a data URL.
                    attribute.value = value.replace(/(^|,\s*)(https?:\/\/[^\s]+|\/\/[^\s]+)/gi,
                        (_, separator, url) => separator + localURL(url, base));
                } else if (["src", "poster", "background", "href", "xlink:href"].includes(name)) {
                    if ((name === "href" || name === "xlink:href") &&
                        ["a", "area"].includes(element.localName)) {
                        const url = webURL(value, base);
                        if (url) attribute.value = url;
                        else element.removeAttributeNode(attribute);
                    } else {
                        const url = localURL(value, base);
                        if (url) attribute.value = url;
                        else element.removeAttributeNode(attribute);
                    }
                }
            }
        }
        for (const video of doc.querySelectorAll("video")) {
            const candidates = [video.getAttribute("src"), ...Array.from(video.querySelectorAll("source[src]"),
                source => source.getAttribute("src"))].filter(Boolean);
            const source = candidates.map(value => {
                try { return new URL(value, localURL(base, base)).href; } catch { return ""; }
            }).find(value => videos.includes(value));
            if (!source) continue;
            const link = doc.createElement("a");
            link.href = source;
            link.setAttribute("aria-label", video.getAttribute("aria-label") || "Play saved video");
            link.style.cssText = "display:block;max-width:100%;text-align:center";
            const poster = video.getAttribute("poster");
            if (poster) {
                const image = doc.createElement("img");
                image.src = poster;
                image.alt = "";
                image.style.cssText = "display:block;max-width:100%;height:auto";
                link.append(image);
            }
            const label = doc.createElement("span");
            label.textContent = "▶ Play saved video";
            link.append(label);
            video.replaceWith(link);
        }
        inlineStyles.forEach((style, index) => {
            // If the publisher changed the stylesheet list during capture, keep
            // the serialized markup rather than assigning rules to the wrong tag.
            const generated = inlineStyles.length === generatedStyles.length && !style.textContent.trim()
                ? generatedStyles[index] : "";
            style.textContent = generated
                ? localCSS(generated, base).replace(/<(?=\/style\b)/gi, "\\3c ")
                : localCSS(style.textContent, base);
        });
        const baseElement = doc.createElement("base");
        baseElement.setAttribute("href", localURL(base, base));
        const policyElement = doc.createElement("meta");
        policyElement.setAttribute("http-equiv", "Content-Security-Policy");
        policyElement.setAttribute("content", policy);
        doc.head.prepend(policyElement, baseElement);

        const localStyles = Object.fromEntries(Object.entries(stylesheets).map(([key, css]) =>
            [key, localCSS(css, key.replace(/^pelican-/, ""))]));
        return { markup: "<!doctype html>" + doc.documentElement.outerHTML, stylesheets: localStyles };
        """#
}

@MainActor
final class OfflineReplayResources: NSObject, WKURLSchemeHandler {
    static let contentSecurityPolicy = [
        "default-src 'none'",
        "base-uri pelican-http: pelican-https:",
        "connect-src 'none'",
        "form-action 'none'",
        "img-src pelican-http: pelican-https: data:",
        "style-src pelican-http: pelican-https: 'unsafe-inline'",
        "font-src pelican-http: pelican-https: data:",
        "media-src pelican-http: pelican-https: data:"
    ].joined(separator: "; ")

    var resources: [String: OfflineDocument.Resource] = [:]

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let key = OfflineDocument.resourceKey(url),
              let resource = resources[key]
        else {
            task.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        let type = resource.encoding.map { "\(resource.mimeType); charset=\($0)" } ?? resource.mimeType
        let headers = [
            "Content-Type": type,
            "Content-Length": String(resource.data.count),
            "Content-Security-Policy": Self.contentSecurityPolicy,
            "Access-Control-Allow-Origin": "*"
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
        else {
            task.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(resource.data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
