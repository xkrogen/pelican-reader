import Foundation
import Testing
@testable import PelicanReader

@MainActor
struct GmailNewsletterClientTests {
    @Test func paginatedImportUsesExactLabelAndDeduplicates() async throws {
        let client = GmailNewsletterClient { request in
            let url = try #require(request.url)
            #expect(url.host == "gmail.googleapis.com")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-token")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let json: String
            switch url.path {
            case "/gmail/v1/users/me/labels":
                json = #"{"labels":[{"name":"Newsletters","id":"wrong"},{"name":"newsletters","id":"Label_42"}]}"#
            case "/gmail/v1/users/me/messages":
                #expect(query.first(where: { $0.name == "labelIds" })?.value == "Label_42")
                #expect(query.first(where: { $0.name == "q" })?.value == "after:1395200")
                switch query.first(where: { $0.name == "pageToken" })?.value {
                case nil: json = #"{"messages":[{"id":"one"},{"id":"two"}],"nextPageToken":"page+2"}"#
                case "page+2":
                    #expect(url.absoluteString.contains("pageToken=page%2B2"))
                    json = #"{"messages":[{"id":"two"},{"id":"three"}]}"#
                default: throw GmailNewsletterClient.Failure.invalidResponse
                }
            case let path where path.hasPrefix("/gmail/v1/users/me/messages/"):
                #expect(query.first(where: { $0.name == "format" })?.value == "full")
                let id = url.lastPathComponent
                json = #"{"id":"\#(id)","payload":{"mimeType":"text/plain","body":{"data":"SGVsbG8"}}}"#
            default: throw GmailNewsletterClient.Failure.invalidResponse
            }
            return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        var imported: [ImportedNewsletter] = []
        let result = try await client.sync(
            accessToken: "synthetic-token", accountID: "test", labelName: "newsletters",
            now: Date(timeIntervalSince1970: 2_000_000), shouldImport: { _ in true }
        ) { imported.append($0) }
        #expect(result == GmailNewsletterClient.SyncResult(imported: 3))
        #expect(imported.map(\.sourceID) == ["gmail:4:test:one", "gmail:4:test:two", "gmail:4:test:three"])
    }

    @Test func httpFailuresAndMalformedResponses() async throws {
        let expired = GmailNewsletterClient { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: GmailNewsletterClient.Failure.httpStatus(401)) {
            try await expired.sync(
                accessToken: "expired", accountID: "test", labelName: "newsletters", shouldImport: { _ in true }, save: { _ in }
            )
        }
        let nonHTTP = GmailNewsletterClient { request in
            (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        await #expect(throws: GmailNewsletterClient.Failure.invalidResponse) {
            try await nonHTTP.sync(
                accessToken: "test", accountID: "test", labelName: "newsletters", shouldImport: { _ in true }, save: { _ in }
            )
        }
        let malformed = GmailNewsletterClient { request in
            (Data("{".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: DecodingError.self) {
            try await malformed.sync(
                accessToken: "test", accountID: "test", labelName: "newsletters", shouldImport: { _ in true }, save: { _ in }
            )
        }
    }

    @Test func repeatedPageTokenStopsPagination() async throws {
        let client = GmailNewsletterClient { request in
            let json = request.url!.path.hasSuffix("labels")
                ? #"{"labels":[{"name":"newsletters","id":"label"}]}"#
                : #"{"nextPageToken":"same"}"#
            return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: GmailNewsletterClient.Failure.repeatedPageToken) {
            try await client.sync(
                accessToken: "test", accountID: "test", labelName: "newsletters", shouldImport: { _ in true }, save: { _ in }
            )
        }
    }
}

extension GmailNewsletterClientTests {
    @Test func skipsKnownIDsAndKeepsValidMessagesWhenIndividualMessagesFail() async throws {
        let client = GmailNewsletterClient { request in
            let url = try #require(request.url)
            switch url.lastPathComponent {
            case "labels":
                return gmailResponse(url, #"{"labels":[{"name":"Reading/News","id":"Label_7"}]}"#)
            case "messages":
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                #expect(query?.first?.value == "Label_7")
                return gmailResponse(url, """
                    {"messages":[{"id":"old"},{"id":"valid"},{"id":"broken"},{"id":"deleted"},{"id":"last"}]}
                    """)
            case "valid", "last":
                return gmailMessageResponse(url)
            case "broken":
                return gmailResponse(url, #"{"id":"broken","payload":{"mimeType":"text/plain","body":{"data":"!"}}}"#)
            case "deleted":
                return gmailResponse(url, "{}", status: 404)
            default:
                Issue.record("Unexpected message request")
                return gmailResponse(url, "{}", status: 500)
            }
        }
        var saved: [String] = []
        let report = try await client.sync(
            accessToken: "synthetic-token",
            accountID: "test",
            labelName: "Reading/News",
            shouldImport: { $0 != "gmail:4:test:old" },
            save: { saved.append($0.sourceID) }
        )
        #expect(report == GmailNewsletterClient.SyncResult(imported: 2, unavailable: 2))
        #expect(saved == ["gmail:4:test:valid", "gmail:4:test:last"])
    }

    @Test func commitsEarlierMessagesWhenTransportFails() async throws {
        let client = GmailNewsletterClient { request in
            let url = try #require(request.url)
            switch url.lastPathComponent {
            case "labels": return gmailResponse(url, gmailLabelResponse)
            case "messages": return gmailResponse(url, #"{"messages":[{"id":"first"},{"id":"offline"}]}"#)
            case "first": return gmailMessageResponse(url)
            default: throw URLError(.notConnectedToInternet)
            }
        }
        var saved: [String] = []
        await #expect(throws: URLError.self) {
            try await client.sync(
                accessToken: "synthetic-token", accountID: "test", labelName: "newsletters",
                shouldImport: { _ in true }, save: { saved.append($0.sourceID) }
            )
        }
        #expect(saved == ["gmail:4:test:first"])
    }

    @Test func fetchesExternalMIMEBodyAndCIDImageButSkipsFileAttachments() async throws {
        let client = GmailNewsletterClient { request in
            let url = try #require(request.url)
            switch url.lastPathComponent {
            case "with-attachments":
                return gmailResponse(url, #"""
                    {"id":"with-attachments","payload":{"mimeType":"multipart/related","parts":[
                    {"mimeType":"text/html","body":{"attachmentId":"body","size":68}},
                    {"mimeType":"image/png","filename":"logo.png","headers":[{"name":"Content-ID","value":"<logo>"}],"body":{"attachmentId":"image"}},
                    {"mimeType":"image/png","filename":"missing.png","headers":[{"name":"Content-ID","value":"<missing>"}],"body":{"attachmentId":"missing"}},
                    {"mimeType":"text/plain","filename":"file.txt","headers":[{"name":"Content-Disposition","value":"attachment"}],"body":{"attachmentId":"file"}}]}}
                    """#)
            case "body":
                #expect(url.path.contains("/messages/with-attachments/attachments/"))
                let encoded = Data(#"<p>Hello</p><img src="cid:logo"><img src="cid:missing">"#.utf8).base64EncodedString()
                return gmailResponse(url, #"{"data":"\#(encoded)"}"#)
            case "image":
                return gmailResponse(url, #"{"data":"aGVsbG8"}"#)
            case "missing":
                return gmailResponse(url, "{}", status: 404)
            default:
                Issue.record("Unexpected attachment request")
                return gmailResponse(url, "{}", status: 500)
            }
        }
        let result = try await client.message(
            GmailNewsletterID(accountID: "account", messageID: "with-attachments"), accessToken: "synthetic-token"
        )
        let output = try #require(String(data: result.snapshot.data, encoding: .utf8))
        #expect(output.contains("<p>Hello</p>"))
        #expect(output.contains("data:image/png;base64,aGVsbG8="))
        #expect(output.contains("cid:missing"))
    }

    @Test func malformedMessagePathIsRejectedBeforeAnyRequest() async {
        let client = GmailNewsletterClient { _ in
            Issue.record("Malformed ID must never reach a request")
            throw GmailNewsletterClient.Failure.invalidResponse
        }
        await #expect(throws: GmailNewsletterClient.Failure.invalidMessageID) {
            try await client.message(GmailNewsletterID(accountID: "test", messageID: "..%2Flabels"), accessToken: "fixture")
        }
    }
}

let gmailLabelResponse = #"{"labels":[{"name":"newsletters","id":"label"}]}"#

func gmailResponse(_ url: URL, _ json: String, status: Int = 200) -> (Data, URLResponse) {
    (Data(json.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

func gmailMessageResponse(_ url: URL) -> (Data, URLResponse) {
    let id = url.lastPathComponent
    return gmailResponse(url, #"{"id":"\#(id)","payload":{"mimeType":"text/plain","body":{"data":"SGVsbG8"}}}"#)
}

extension GmailNewsletterClientTests {
    @Test func backfillFetchesOnlyFromHeader() async throws {
        let client = GmailNewsletterClient(execute: { request in
            let url = try #require(request.url)
            #expect(url.host == "gmail.googleapis.com")
            #expect(url.path == "/gmail/v1/users/me/messages/demo")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items.contains(.init(name: "format", value: "metadata")))
            #expect(items.contains(.init(name: "metadataHeaders", value: "From")))
            #expect(items.contains(.init(name: "fields", value: "id,payload(headers)")))
            return gmailResponse(url, #"{"id":"demo","payload":{"headers":[{"name":"From","value":"Daily <editor@news.example.org>"}]}}"#)
        })
        let identity = GmailNewsletterID(accountID: "fixture", messageID: "demo")
        let domain = try await client.senderDomain(identity, accessToken: "fixture")
        #expect(domain == "news.example.org")
    }
}
