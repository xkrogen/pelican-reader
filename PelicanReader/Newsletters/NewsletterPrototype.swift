#if DEBUG
import Foundation

enum NewsletterPrototype {
    static func samples() throws -> [ImportedNewsletter] {
        let json = #"""
        {"id":"welcome-1","payload":{"mimeType":"multipart/alternative","headers":[{"name":"Subject","value":"The Pelican Post"}],"parts":[{"mimeType":"text/plain","body":{"data":"SGVsbG8gZnJvbSB0aGUgUGVsaWNhbiBQb3N0Lg"}},{"mimeType":"text/html","body":{"data":"PGgxPlRoZSBQZWxpY2FuIFBvc3Q8L2gxPjxwPkEgc2FtcGxlIG5ld3NsZXR0ZXIgd2l0aCBhbiA8YSBocmVmPSJodHRwOi8vMTI3LjAuMC4xOjg3NjUvc3RhcnQiPmFydGljbGUgbGluazwvYT4uPC9wPg"}}]}}
        """#
        let message = try JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
        return [try NewsletterContent(message).makeNewsletter(accountID: "synthetic")]
    }
}
#endif
