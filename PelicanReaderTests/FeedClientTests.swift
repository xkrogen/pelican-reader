import Foundation
import Testing
@testable import PelicanReader

struct FeedClientTests {
    private let root = URL(string: "https://example.test/feed")!

    @Test func rssUsesArticleLinksAndFiltersDatedHistory() async throws {
        let client = FeedClient { request, pagination in
            #expect(!pagination)
            return try response(request, """
            <rss version="2.0"><channel>
              <title>City &amp; Harbor</title>
              <item>
                <guid isPermaLink="false">opaque-1</guid>
                <link>/stories/new#section</link>
                <title><![CDATA[New pier]]></title>
                <pubDate>Mon, 7 Dec 2026 06:05:04 +0000</pubDate>
              </item>
              <item><guid>https://example.test/old</guid><pubDate>Fri, 27 Nov 2026 06:05:04 GMT</pubDate></item>
              <item><link>/undated</link></item>
              <item><guid>not-a-url</guid><link>javascript:alert(1)</link></item>
              <item><link>https://someone:secret@example.test/private</link></item>
            </channel></rss>
            """)
        }
        let cutoff = ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z")
        let result = try await client.fetch(root, since: #require(cutoff), scope: .recent)
        #expect(result.title == "City & Harbor")
        #expect(result.entries.map(\.id) == ["opaque-1", "https://example.test/undated"])
        #expect(result.entries.first?.url.absoluteString == "https://example.test/stories/new")
        #expect(result.entries.first?.title == "New pier")
        #expect(result.entries.first?.date == ISO8601DateFormatter().date(from: "2026-12-07T06:05:04Z"))
    }

    @Test func atomResolvesXMLBaseAndFollowsAnUnorderedArchiveWithoutDuplicates() async throws {
        let client = FeedClient { request, pagination in
            let url = try #require(request.url)
            if pagination {
                #expect(url.absoluteString == "https://example.test/blog/archive")
                return try response(request, """
                <feed xmlns="http://www.w3.org/2005/Atom">
                  <title>Archive</title>
                  <link rel="next" href="/feed"/>
                  <entry><id>first</id><link href="/other-version"/></entry>
                  <entry><id>duplicate-url</id><link href="/blog/articles/first#top"/></entry>
                  <entry><id>archive</id><link href="/old"/><published>2026-10-01T00:00:00Z</published></entry>
                  <entry><id>later</id><link href="/later"/><published>2026-12-05T00:00:00.500Z</published></entry>
                  <entry><id>undated</id><link href="/unrecorded"/></entry>
                </feed>
                """)
            }
            return try response(request, """
            <feed xmlns="http://www.w3.org/2005/Atom" xml:base="/blog/">
              <title>Harbor dispatch</title>
              <link rel="next" href="archive"/>
              <entry xml:base="articles/">
                <id>first</id>
                <title type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">First <b>dispatch</b></div></title>
                <link rel="enclosure" href="/attachment"/>
                <link href="first"/>
                <published>2026-12-06T12:00:00Z</published>
                <updated>2026-12-07T00:00:00Z</updated>
              </entry>
            </feed>
            """)
        }
        let all = try await client.fetch(root, since: nil, scope: .history)
        #expect(all.title == "Harbor dispatch")
        #expect(all.entries.map(\.id) == ["first", "archive", "later", "undated"])
        #expect(all.entries.first?.url.absoluteString == "https://example.test/blog/articles/first")
        #expect(all.entries.first?.title == "First dispatch")
        #expect(all.entries.first?.date == ISO8601DateFormatter().date(from: "2026-12-06T12:00:00Z"))
        #expect(!all.truncated)

        let cutoff = try #require(ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z"))
        let recent = try await client.fetch(root, since: cutoff, scope: .history)
        #expect(recent.entries.map(\.id) == ["first", "later"])
    }

    @Test func jsonFeedUsesExternalLinkAndRejectsCrossOriginPagination() async throws {
        let client = FeedClient { request, pagination in
            #expect(!pagination)
            return try response(request, """
            {
              "version": "https://jsonfeed.org/version/1.1",
              "title": "Harbor Dispatch",
              "next_url": "https://external.test/page2",
              "items": [
                {"id": "article", "url": "file:///path", "external_url": "https://articles.test/one", "date_modified": "2026-12-07T12:30:00Z"},
                {"id": "no-link", "content_text": "Read this standalone entry"}
              ]
            }
            """)
        }
        let result = try await client.fetch(root, since: nil, scope: .history)
        #expect(result.entries.map(\.id) == ["article"])
        #expect(result.entries.first?.url.absoluteString == "https://articles.test/one")
        #expect(result.truncated)
    }

    @Test func recentRefreshStopsAfterOneBatchAndOffersHistory() async throws {
        let client = FeedClient { request, _ in
            let page = Int(request.url?.lastPathComponent ?? "") ?? 0
            #expect(page < 8)
            return try response(request, """
            {"version":"https://jsonfeed.org/version/1","title":"Large feed","next_url":"/\(page + 1)",
             "items":[{"id":"item-\(page)","url":"/articles/\(page)","date_published":"2026-12-07T00:00:00Z"}]}
            """)
        }
        let cutoff = try #require(ISO8601DateFormatter().date(from: "2026-12-01T00:00:00Z"))
        let result = try await client.fetch(root, since: cutoff, scope: .recent)
        #expect(result.entries.count == 8)
        #expect(result.needsHistory)
        #expect(result.continuation == nil)
        #expect(!result.truncated)
    }

    @Test func continuationImportsAllPagesAndStopsCycles() async throws {
        let client = FeedClient { request, _ in
            let page = Int(request.url?.lastPathComponent ?? "") ?? 0
            let next = page == 32 ? "feed" : String(page + 1)
            return try response(request, """
            {"version":"https://jsonfeed.org/version/1","title":"Large feed","next_url":"/\(next)",
             "items":[{"id":"item-\(page)","url":"/articles/\(page)"}]}
            """)
        }
        var result = try await client.fetch(root, since: nil, scope: .history)
        #expect(result.entries.count == 8)
        var count = result.entries.count
        for _ in 0..<4 {
            let cursor = try #require(result.continuation)
            result = try await client.fetch(root, since: nil, scope: .history, continuing: cursor)
            count += result.entries.count
        }
        #expect(count == 33)
        #expect(result.continuation == nil)
        #expect(!result.truncated)
        #expect(!result.needsHistory)
    }

    @Test func rejectsXMLDTDInvalidFormatAndLargeResponse() async throws {
        let doctype = FeedClient { request, _ in
            try response(request, """
            <!DOCTYPE rss [<!ENTITY external SYSTEM "file:///private/path">]>
            <rss><channel><title>&external;</title></channel></rss>
            """)
        }
        await #expect(throws: FeedClient.Failure.unsupportedFeed) { try await doctype.fetch(root, since: nil, scope: .history) }

        let notFeed = FeedClient { request, _ in try response(request, "<html>Web page</html>") }
        await #expect(throws: FeedClient.Failure.unsupportedFeed) { try await notFeed.fetch(root, since: nil, scope: .history) }

        let oversized = FeedClient { request, _ in
            (Data(repeating: 0, count: 2 * 1024 * 1024 + 1), try httpResponse(request))
        }
        await #expect(throws: FeedClient.Failure.tooLarge) { try await oversized.fetch(root, since: nil, scope: .history) }
        await #expect(throws: FeedClient.Failure.invalidURL) {
            try await oversized.fetch(URL(fileURLWithPath: "/feed"), since: nil, scope: .history)
        }
    }
}

private func response(_ request: URLRequest, _ body: String) throws -> (Data, HTTPURLResponse) {
    (Data(body.utf8), try httpResponse(request))
}

private func httpResponse(_ request: URLRequest) throws -> HTTPURLResponse {
    let url = try #require(request.url)
    return try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
}
