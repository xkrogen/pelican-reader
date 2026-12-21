import SwiftUI

struct BuildInfo: Decodable {
    let revision: String?
    let published: Date?
    let built: Date

    static func read(from bundle: Bundle) -> BuildInfo? {
        guard let url = bundle.url(forResource: "BuildInfo", withExtension: "plist"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(BuildInfo.self, from: data)
    }

    private enum CodingKeys: String, CodingKey { case revision, published, built }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        revision = try values.decodeIfPresent(String.self, forKey: .revision)
        published = try values.decodeIfPresent(Int.self, forKey: .published).map { Date(timeIntervalSince1970: Double($0)) }
        built = Date(timeIntervalSince1970: Double(try values.decode(Int.self, forKey: .built)))
    }
}

enum SigningLifetime {
    static func remaining(_ seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "Expired" }
        if seconds < 60 { return "< 1 min" }
        let unit = seconds >= 86400 ? 3600 : 60
        let rounded = Int(seconds) / unit * unit
        return Duration.seconds(rounded).formatted(.units(
            allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 2
        ))
    }

    // The CMS envelope is binary. Only decode the embedded XML for display.
    // Signature and entitlement validation remain part of the Mac installer.
    static func expiration(_ profile: Data) -> Date? {
        guard let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.upperBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                from: profile[start.lowerBound..<end.upperBound], format: nil
              ) as? [String: Any] else { return nil }
        return plist["ExpirationDate"] as? Date
    }

    static func earliestExpiration(in app: URL) -> Date? {
        guard let reader = try? Data(contentsOf: app.appending(path: "embedded.mobileprovision")),
              let share = try? Data(contentsOf: app.appending(path: "PlugIns/PelicanShare.appex/embedded.mobileprovision")),
              let readerDate = expiration(reader), let shareDate = expiration(share) else { return nil }
        return min(readerDate, shareDate)
    }
}

struct VersionSection: View {
    private static let info = BuildInfo.read(from: .main)
    private static let expiration = SigningLifetime.earliestExpiration(in: Bundle.main.bundleURL)

    var body: some View {
        Section {
            LabeledContent("Version", value: version)
            LabeledContent("Published", value: timestamp(Self.info?.published))
            LabeledContent("Built", value: timestamp(Self.info?.built))
            if let expiration = Self.expiration {
                LabeledContent("Signing expires", value: timestamp(expiration))
                TimelineView(.everyMinute) { context in
                    let seconds = expiration.timeIntervalSince(context.date)
                    LabeledContent("Time remaining") {
                        Text(SigningLifetime.remaining(seconds))
                            .foregroundStyle(seconds < 86400 ? Color.orange : Color.secondary)
                    }
                }
            } else {
                #if targetEnvironment(simulator)
                LabeledContent("Signing", value: "Simulator")
                #else
                LabeledContent("Signing expires", value: "Unavailable")
                #endif
            }
        } header: {
            Text("Pelican Reader")
        } footer: {
            Text("Published is the date of the code change. Renewing the app can change the build time without changing the version.")
        }
    }

    private var version: String {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        guard let revision = Self.info?.revision else { return name }
        return "\(name) · \(revision.prefix(8))"
    }

    private func timestamp(_ date: Date?) -> String {
        date?.formatted(date: .abbreviated, time: .shortened) ?? "Unavailable"
    }
}
