import Foundation
import WebKit

struct OfflinePageResource: Codable, Equatable, Sendable {
    let data: Data
    let mimeType: String
}

struct OfflinePageBundle: Codable, Equatable, Sendable {
    let entryPath: String
    let resources: [String: OfflinePageResource]
    var imagePaths: [String: String]?
}

enum OfflinePageCapture {
    private static let pageLimit = 4 * 1024 * 1024
    private static let resourceLimit = 8 * 1024 * 1024
    private static let bundleLimit = 32 * 1024 * 1024
    private static let requestLimit = 288

    @MainActor
    static func capture(snapshot: PageSnapshot, in webView: WKWebView) async -> OfflinePageBundle? {
        let originalURL = snapshot.originalURL
        guard let entryPath = path(for: originalURL),
              let archive = try? OfflineDocument(snapshot: snapshot),
              archive.markup.contains("<script")
        else { return nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: configuration, delegate: PublicPageRequests(), delegateQueue: nil)
        let deadline = ContinuousClock.now + .seconds(18)
        let timeout = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            session.invalidateAndCancel()
        }
        defer {
            timeout.cancel()
            session.invalidateAndCancel()
        }

        // Framework boot code expects the original response rather than a serialized, hydrated DOM.
        // The archive remains the reading copy if the public response differs from the live article.
        guard let entry = await fetch(originalURL, from: session, limit: pageLimit),
              entry.mimeType == "text/html",
              let source = String(data: entry.data, encoding: .utf8),
              let evidence = await discover(in: webView, source: source, hasGeneratedStyles: archive.hasGeneratedStyles,
                                            deadline: deadline),
              let requiredAddresses = evidence["required"], let observedAddresses = evidence["observed"]
        else { return nil }

        let starter = Data(removingNetworkHints(from: source).utf8)
        var resources = [entryPath: OfflinePageResource(data: starter, mimeType: "text/html; charset=utf-8")]
        var remaining = bundleLimit - starter.count
        let required = requiredAddresses.compactMap(URL.init(string:)).filter { sameOrigin($0, originalURL) }
        var queue = required + observedAddresses.compactMap(URL.init(string:))
        var visited: Set<String> = [entryPath]
        var workerModules = TurbopackWorkerModules()
        var index = 0
        while index < queue.count, visited.count <= requestLimit, remaining > 0,
              ContinuousClock.now < deadline, !Task.isCancelled {
            var batch: [URL] = []
            while index < queue.count, batch.count < 8, visited.count <= requestLimit {
                let url = queue[index]
                index += 1
                guard sameOrigin(url, originalURL), let key = path(for: url),
                      visited.insert(key).inserted
                else { continue }
                batch.append(url)
            }
            let limit = min(resourceLimit, remaining)
            var candidates = [URL: OfflinePageResource]()
            var missing: [URL] = []
            for url in batch {
                if let key = OfflineDocument.resourceKey(url), let saved = archive.resources[key],
                   saved.data.count <= limit, isStaticResource(saved.mimeType) {
                    candidates[url] = OfflinePageResource(data: saved.data, mimeType: saved.mimeType)
                } else {
                    missing.append(url)
                }
            }
            if !missing.isEmpty {
                await withTaskGroup(of: (URL, OfflinePageResource?).self) { group in
                    for url in missing {
                        group.addTask {
                            let resource = await fetch(url, from: session, limit: limit)
                            let usable = resource.flatMap { isStaticResource($0.mimeType) ? $0 : nil }
                            return (url, usable)
                        }
                    }
                    for await (url, resource) in group { candidates[url] = resource }
                }
            }
            for url in batch {
                guard let key = path(for: url), let resource = candidates[url],
                      resource.data.count <= remaining
                else { continue }
                resources[key] = resource
                remaining -= resource.data.count
                for dependency in dependencies(in: resource, relativeTo: url, workerModules: &workerModules)
                where queue.count < requestLimit * 4 {
                    queue.append(dependency)
                }
            }
            let workerChunks = workerModules.takeResolvedChunks()
                .compactMap { URL(string: $0, relativeTo: originalURL)?.absoluteURL }
            queue.insert(contentsOf: workerChunks, at: max(index, required.count))
        }
        guard !Task.isCancelled,
              required.allSatisfy({ url in path(for: url).flatMap { resources[$0] } != nil })
        else { return nil }
        // Only expose independently downloaded, public images to publisher JS.
        // Never copy a credentialed cross-origin response into the loopback origin.
        var imagePaths: [String: String] = [:]
        let outside = (evidence["outside"] ?? []).prefix(min(24, max(0, requestLimit - visited.count)))
        for start in stride(from: 0, to: outside.count, by: 6) {
            guard ContinuousClock.now < deadline, !Task.isCancelled, remaining > 0 else { break }
            await withTaskGroup(of: (String, OfflinePageResource?).self) { group in
                for address in outside.dropFirst(start).prefix(6) {
                    guard let url = NewsletterImageRequest.eligible(address) else { continue }
                    group.addTask {
                        let response = await NewsletterImageRequest.download(url)
                        if let response, response.mimeType == "image/svg+xml" {
                            return (address, response)
                        }
                        return (address, response.flatMap(NewsletterOfflineImages.validated))
                    }
                }
                for await (address, image) in group {
                    guard let image, image.data.count <= remaining else { continue }
                    if image.mimeType == "image/svg+xml" {
                        // SVG must remain an image. Never give it a navigable loopback route.
                        let dataURL = "data:image/svg+xml;base64," + image.data.base64EncodedString()
                        guard dataURL.utf8.count <= remaining else { continue }
                        imagePaths[address] = dataURL
                        remaining -= dataURL.utf8.count
                        continue
                    }
                    let key = "/.pelican-images/" + UUID().uuidString
                    resources[key] = image
                    imagePaths[address] = key
                    remaining -= image.data.count
                }
            }
        }
        return OfflinePageBundle(entryPath: entryPath, resources: resources,
                                 imagePaths: imagePaths.isEmpty ? nil : imagePaths)
    }

    @MainActor
    private static func discover(
        in webView: WKWebView, source: String, hasGeneratedStyles: Bool, deadline: ContinuousClock.Instant
    ) async -> [String: [String]]? {
        await withCheckedContinuation { continuation in
            var completed = false
            func finish(_ evidence: [String: [String]]?) {
                guard !completed else { return }
                completed = true
                continuation.resume(returning: evidence)
            }
            let timeout = Task {
                guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
                finish(nil)
            }
            webView.callAsyncJavaScript(
                compareAndDiscover, arguments: ["source": source, "hasGeneratedStyles": hasGeneratedStyles],
                in: nil, in: .defaultClient
            ) { result in
                timeout.cancel()
                finish((try? result.get()) as? [String: [String]])
            }
        }
    }

    private static func path(for url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.user == nil, parts.password == nil, parts.scheme != nil
        else { return nil }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        let key = path + (parts.percentEncodedQuery.map { "?\($0)" } ?? "")
        return key.utf8.count <= 8192 ? key : nil
    }

    private static func sameOrigin(_ url: URL, _ originalURL: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              scheme == originalURL.scheme?.lowercased(),
              let host = url.host()?.lowercased(), host == originalURL.host()?.lowercased(),
              url.user() == nil, url.password() == nil
        else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        return (url.port ?? defaultPort) == (originalURL.port ?? defaultPort)
    }

    private static func fetch(_ url: URL, from session: URLSession, limit: Int) async -> OfflinePageResource? {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  let mimeType = response.mimeType?.lowercased(),
                  response.expectedContentLength <= Int64(limit)
            else { return nil }
            var data = Data()
            if response.expectedContentLength > 0 {
                data.reserveCapacity(Int(response.expectedContentLength))
            }
            for try await byte in bytes {
                guard data.count < limit else { return nil }
                data.append(byte)
            }
            return data.isEmpty ? nil : OfflinePageResource(data: data, mimeType: mimeType)
        } catch {
            return nil
        }
    }

    private static func isJavaScript(_ mimeType: String) -> Bool {
        ["application/javascript", "application/x-javascript", "text/javascript", "text/ecmascript",
         "application/ecmascript", "application/x-ecmascript"].contains(mimeType)
    }

    private static func isStaticResource(_ mimeType: String) -> Bool {
        isJavaScript(mimeType) || mimeType == "text/css" || mimeType == "video/mp4" ||
            mimeType == "application/wasm" || mimeType == "application/font-woff" ||
            mimeType == "application/vnd.ms-fontobject" || mimeType.hasPrefix("image/") ||
            mimeType.hasPrefix("font/") || mimeType.hasPrefix("audio/")
    }

    private static func removingNetworkHints(from html: String) -> String {
        html.replacingOccurrences(
            of: #"(?i)<link\b(?=[^>]*\brel\s*=\s*(?:["'](?:preconnect|dns-prefetch)["']|(?:preconnect|dns-prefetch)(?=[\s/>])))[^>]*>"#,
            with: "",
            options: .regularExpression
        )
    }

    private static func dependencies(
        in resource: OfflinePageResource, relativeTo url: URL, workerModules: inout TurbopackWorkerModules
    ) -> [URL] {
        if resource.mimeType == "text/css", let css = String(data: resource.data, encoding: .utf8) {
            return matches(#"(?i)(?:\burl\(\s*|@import\s+)["']?([^"'\s);]+)"#, in: css, limit: 24)
                .filter { !$0.hasPrefix("#") && !$0.hasPrefix("data:") }
                .compactMap { URL(string: $0, relativeTo: url)?.absoluteURL }
        }
        guard isJavaScript(resource.mimeType), let script = String(data: resource.data, encoding: .utf8)
        else { return [] }
        let imports = matches(
            #"(?:\bfrom\s*|\bimport\s*\(?\s*|\bimportScripts\(\s*|\b(?:Shared)?Worker\(\s*(?:new\s+URL\(\s*)?)["']((?:\.{1,2}/|/)[^"'\s]{1,512})["']"#,
            in: script, limit: 16
        )
        // Turbopack emits a worker bootstrap and its import list as literal paths.
        // Read only that list. The general chunk table also contains unrelated routes.
        let workerGroups = matches(
            #"["'](static/(?:immutable/)?chunks/turbopack-worker-[^"']+["'],\s*\[[^\]]{0,2048}\])"#,
            in: script, limit: 8
        )
        let workerPaths = workerGroups.flatMap {
            matches(#"(static/(?:immutable/)?chunks/[\w.-]+\.js)"#, in: $0, limit: 12)
        }.map { "/_next/\($0)" }
        workerModules.observe(script, containsWorker: !workerGroups.isEmpty)
        return (imports + workerPaths).compactMap { URL(string: $0, relativeTo: url)?.absoluteURL }
    }

    private struct TurbopackWorkerModules {
        private var requested: Set<String> = []
        private var resolved: Set<String> = []
        private var registries: [String] = []
        private var dirty = false

        mutating func observe(_ script: String, containsWorker: Bool) {
            if containsWorker {
                for id in matches(#"\.A\((\d{1,10})\)"#, in: script, limit: 8) where requested.count < 24 {
                    dirty = requested.insert(id).inserted || dirty
                }
            }
            if registries.count < 8, script.contains(#"=>Promise.all(["static/"#) {
                registries.append(script)
                dirty = true
            }
        }

        // Related lazy modules are called from worker-owning chunks, and their
        // file paths live in a shared registry that also lists unrelated pages.
        mutating func takeResolvedChunks() -> [String] {
            guard dirty else { return [] }
            dirty = false
            var chunks: [String] = []
            for id in requested.subtracting(resolved).sorted() {
                let declaration = #"(?<!\d)\#(id),[$\w]+=>\{[$\w]+\.v\([$\w]+=>Promise\.all\((\[[^\]]{1,2048}\])"#
                for registry in registries {
                    guard let paths = matches(declaration, in: registry, limit: 1).first else { continue }
                    let files = matches(#"(static/(?:immutable/)?chunks/[\w.-]+\.(?:js|css))"#, in: paths, limit: 8)
                    guard !files.isEmpty else { continue }
                    chunks.append(contentsOf: files.map { "/_next/\($0)" })
                    resolved.insert(id)
                    break
                }
            }
            return chunks
        }
    }

    private static func matches(_ pattern: String, in text: String, limit: Int) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var found: [String] = []
        regex.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { item, _, stop in
            if let item, let range = Range(item.range(at: 1), in: text) {
                found.append(String(text[range]))
                if found.count == limit { stop.pointee = true }
            }
        }
        return found
    }

    private static let compareAndDiscover = #"""
        const template = document.createElement("template");
        template.innerHTML = source;
        const fresh = template.content;
        const root = tree => tree.querySelector("article") ?? tree.querySelector("main") ?? tree.body ?? tree;
        const clean = text => text.replace(/\s+/g, " ").trim();
        const widgetText = 'button, select, output, svg, [role="status"], [aria-live]';
        const baseline = tree => [...root(tree).querySelectorAll("h1,h2,h3,h4,p,blockquote,figcaption")]
            .filter(element => !element.closest(widgetText))
            .map(element => {
                const copy = element.cloneNode(true);
                copy.querySelectorAll(widgetText).forEach(widget => widget.remove());
                return clean(copy.textContent);
            }).filter(Boolean).join("\n");
        const liveText = baseline(document);
        if (!liveText || liveText !== baseline(fresh)) return null;
        if (clean(document.title) !== clean(fresh.querySelector("title")?.textContent ?? "")) return null;
        for (const prior of root(fresh).querySelectorAll("[id][aria-expanded], [id][hidden], details[id]")) {
            const live = document.getElementById(prior.id);
            if (!live || ["hidden", "open", "aria-expanded"].some(attr =>
                prior.getAttribute(attr) !== live.getAttribute(attr))) return null;
        }
        const runnable = [...fresh.querySelectorAll("script:not([nomodule])")].filter(script =>
            /^(?:|module|(?:application|text)\/(?:java|ecma)script)$/i.test(script.type) &&
            (script.hasAttribute("src") || script.textContent.trim()));
        if (runnable.length === 0) return null;
        const base = new URL(fresh.querySelector("base[href]")?.getAttribute("href") ?? location.href, location.href);
        if (base.origin !== location.origin) return null;
        const references = elements => elements.map(element => element.getAttribute("src") ?? element.getAttribute("href"));
        const local = values => [...new Set(values.slice(0, 1024).flatMap(value => {
            try {
                const url = new URL(value, base);
                if (url.origin !== location.origin || url.username || url.password) return [];
                url.hash = "";
                return [url.href];
            } catch { return []; }
        }))].slice(0, 512);
        const scripts = references(runnable.filter(script => script.hasAttribute("src")));
        if (local(scripts).length === 0 && runnable.every(script => script.hasAttribute("src"))) return null;
        // If the live page composes generated CSS with styles from a CDN, favor
        // the archive that has both. The loopback bundle can only serve the page's origin.
        if (hasGeneratedStyles && [...document.styleSheets].some(sheet =>
            !sheet.disabled && sheet.href && matchMedia(sheet.media.mediaText || "all").matches &&
            local([sheet.href]).length === 0)) return null;
        const sheets = references([...fresh.querySelectorAll('link[rel~="stylesheet"]')]);
        const loaded = performance.getEntriesByType("resource");
        const code = loaded.filter(entry => ["script", "css", "link", "font"].includes(entry.initiatorType));
        const images = Array.from(document.images, image => image.currentSrc || image.src).filter(Boolean);
        const media = Array.from(document.querySelectorAll("video[src], video source[src]"), video => video.src);
        const publicImages = new Set();
        for (const el of fresh.querySelectorAll("img, picture source")) {
            const candidates = (el.getAttribute("srcset") || "").split(/,\s+/).map(x => x.trim().split(/\s+/)[0]);
            for (const raw of [el.getAttribute("src"), ...candidates]) {
                if (!raw) continue;
                try {
                    const url = new URL(raw, base);
                    if (url.origin !== location.origin) publicImages.add(url.href);
                } catch {}
            }
        }
        const outside = [...new Set(images.filter(value => publicImages.has(value)))].slice(0, 24);
        return { outside, required: local([...scripts, ...sheets]), observed: local([...code.map(entry => entry.name), ...images, ...media]) };
        """#
}

private final class PublicPageRequests: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        return (trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
