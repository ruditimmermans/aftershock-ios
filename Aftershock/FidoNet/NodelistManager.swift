//
//  NodelistManager.swift
//  Aftershock
//
//  FidoNet FTS-0005 (St. Louis format) nodelist parser, local cache,
//  automatic daily/weekly updater via https://nodelist.fidonet.cc/nodelists,
//  and fast node/sysop/BBS lookup engine.
//

import Foundation
#if canImport(Compression)
import Compression
#endif

public struct NodelistEntry: Codable, Equatable {
    public let zone: Int
    public let net: Int
    public let node: Int
    public let point: Int
    public let keyword: String
    public let systemName: String
    public let location: String
    public let sysopName: String
    public let phone: String
    public let baudRate: String
    public let flags: String

    public init(
        zone: Int,
        net: Int,
        node: Int,
        point: Int = 0,
        keyword: String = "",
        systemName: String,
        location: String,
        sysopName: String,
        phone: String = "",
        baudRate: String = "",
        flags: String = ""
    ) {
        self.zone = zone
        self.net = net
        self.node = node
        self.point = point
        self.keyword = keyword
        self.systemName = systemName
        self.location = location
        self.sysopName = sysopName
        self.phone = phone
        self.baudRate = baudRate
        self.flags = flags
    }

    public var address: String {
        if point > 0 {
            return "\(zone):\(net)/\(node).\(point)"
        }
        return "\(zone):\(net)/\(node)"
    }

    public var displaySysop: String {
        let trimmed = sysopName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Sysop" : trimmed
    }

    public var isDownOrHold: Bool {
        let lowered = keyword.lowercased()
        return lowered == "down" || lowered == "hold"
    }

    public func toAddressBookEntry() -> AddressBookEntry {
        var noteParts: [String] = []
        if !location.isEmpty {
            noteParts.append(location)
        }
        if !keyword.isEmpty {
            noteParts.append(keyword)
        }
        return AddressBookEntry(
            id: "nodelist-\(address)",
            name: displaySysop,
            ftnAddress: address,
            systemName: systemName,
            notes: noteParts.joined(separator: " • ")
        )
    }
}

public struct NodelistMetadata: Codable, Equatable {
    public let lastUpdated: Date
    public let sourceURL: String
    public let filename: String
    public let headerSummary: String
    public let nodeCount: Int

    public init(
        lastUpdated: Date,
        sourceURL: String,
        filename: String,
        headerSummary: String,
        nodeCount: Int
    ) {
        self.lastUpdated = lastUpdated
        self.sourceURL = sourceURL
        self.filename = filename
        self.headerSummary = headerSummary
        self.nodeCount = nodeCount
    }
}

public enum NodelistError: Error, LocalizedError {
    case invalidURL
    case alreadyUpdating
    case httpError(Int)
    case emptyResponse
    case parseFailed
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return NSLocalizedString("Invalid nodelist URL (must start with http:// or https://)", comment: "")
        case .alreadyUpdating:
            return NSLocalizedString("A nodelist update is already in progress.", comment: "")
        case .httpError(let code):
            return String(format: NSLocalizedString("Server returned HTTP status %d while downloading the nodelist.", comment: ""), code)
        case .emptyResponse:
            return NSLocalizedString("Downloaded nodelist file was empty.", comment: "")
        case .parseFailed:
            return NSLocalizedString("Could not parse any FidoNet nodes from the downloaded file.", comment: "")
        case .networkError(let detail):
            return detail
        }
    }
}

/// FTS-0005 (St. Louis format) FidoNet Nodelist parser.
public enum NodelistParser {

    public static func parse(text: String) -> (entries: [NodelistEntry], headerSummary: String) {
        var entries: [NodelistEntry] = []
        entries.reserveCapacity(max(64, text.utf8.count / 80))
        var headerSummary = ""

        var currentZone = 0
        var currentNet = 0
        var currentNode = 0

        for rawLineSub in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) {
            var lineSub = rawLineSub
            // Stop or strip DOS EOF marker (0x1A / Ctrl-Z)
            if let eofIdx = lineSub.firstIndex(of: "\u{1A}") {
                lineSub = lineSub[..<eofIdx]
            }
            let trimmed = trimSpaces(lineSub)
            if trimmed.isEmpty { continue }

            if trimmed.first == ";" {
                if headerSummary.isEmpty {
                    var comment = trimmed.dropFirst()
                    if comment.hasPrefix("A ") || comment.hasPrefix("S ") || comment.hasPrefix("U ") || comment.hasPrefix("F ") {
                        comment = comment.dropFirst(2)
                    }
                    let cleanComment = trimSpaces(comment)
                    if !cleanComment.isEmpty {
                        headerSummary = String(cleanComment)
                    }
                }
                continue
            }

            let fields = trimmed.split(separator: ",", maxSplits: 7, omittingEmptySubsequences: false)
            guard fields.count >= 6 else { continue }

            let rawKeywordSub = trimSpaces(fields[0])
            guard let number = Int(trimSpaces(fields[1])), number >= 0 else {
                continue
            }

            let rawKeyword = String(rawKeywordSub)
            let keywordLower = rawKeyword.lowercased()

            let entryZone: Int
            let entryNet: Int
            let entryNode: Int
            let entryPoint: Int

            switch keywordLower {
            case "zone":
                currentZone = number
                currentNet = number
                currentNode = 0
                entryZone = currentZone
                entryNet = currentNet
                entryNode = 0
                entryPoint = 0
            case "region":
                guard currentZone > 0 else { continue }
                currentNet = number
                currentNode = 0
                entryZone = currentZone
                entryNet = currentNet
                entryNode = 0
                entryPoint = 0
            case "host":
                guard currentZone > 0 else { continue }
                currentNet = number
                currentNode = 0
                entryZone = currentZone
                entryNet = currentNet
                entryNode = 0
                entryPoint = 0
            case "point":
                guard currentZone > 0 else { continue }
                entryZone = currentZone
                entryNet = currentNet
                entryNode = currentNode
                entryPoint = number
            default:
                // Hub, Pvt, Hold, Down, or empty keyword (regular node)
                guard currentZone > 0 else { continue }
                currentNode = number
                entryZone = currentZone
                entryNet = currentNet
                entryNode = number
                entryPoint = 0
            }

            let systemName = decodeNodelistField(fields[2])
            let location = decodeNodelistField(fields[3])
            let sysopName = decodeNodelistField(fields[4])
            let phone = String(trimSpaces(fields[5]))
            let baudRate = fields.count > 6 ? String(trimSpaces(fields[6])) : ""
            let flags = fields.count > 7 ? String(trimSpaces(fields[7])) : ""

            entries.append(NodelistEntry(
                zone: entryZone,
                net: entryNet,
                node: entryNode,
                point: entryPoint,
                keyword: rawKeyword,
                systemName: systemName,
                location: location,
                sysopName: sysopName,
                phone: phone,
                baudRate: baudRate,
                flags: flags
            ))
        }

        return (entries, headerSummary)
    }

    private static func trimSpaces(_ sub: Substring) -> Substring {
        var start = sub.startIndex
        var end = sub.endIndex
        while start < end && (sub[start] == " " || sub[start] == "\t") {
            start = sub.index(after: start)
        }
        while end > start {
            let prev = sub.index(before: end)
            if sub[prev] == " " || sub[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return sub[start..<end]
    }

    private static func decodeNodelistField(_ raw: Substring) -> String {
        let trimmed = trimSpaces(raw)
        if trimmed.contains("_") {
            return String(trimmed).replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: .whitespaces)
        }
        return String(trimmed)
    }
}

public final class NodelistManager {

    public static let shared = NodelistManager()
    public static let didUpdateNotification = Notification.Name("AftershockNodelistDidUpdate")
    public static let stateChangedNotification = Notification.Name("AftershockNodelistStateDidChange")

    private struct AddressKey: Hashable {
        let zone: Int
        let net: Int
        let node: Int
        let point: Int
    }

    private struct IndexedEntry {
        let entry: NodelistEntry
        let addressLower: String
        let sysopLower: String
        let systemLower: String
        let searchBlob: String
    }

    private struct NodelistIndex {
        let entries: [NodelistEntry]
        let indexedEntries: [IndexedEntry]
        let entriesByZone: [Int: [IndexedEntry]]
        let rawEntriesByZone: [Int: [NodelistEntry]]
        let zones: [Int]
        let byAddress: [AddressKey: NodelistEntry]

        static let empty = NodelistIndex(
            entries: [],
            indexedEntries: [],
            entriesByZone: [:],
            rawEntriesByZone: [:],
            zones: [],
            byAddress: [:]
        )

        static func build(from entries: [NodelistEntry]) -> NodelistIndex {
            guard !entries.isEmpty else { return .empty }
            var indexed: [IndexedEntry] = []
            indexed.reserveCapacity(entries.count)
            var byZone: [Int: [IndexedEntry]] = [:]
            var rawByZone: [Int: [NodelistEntry]] = [:]
            var byAddress: [AddressKey: NodelistEntry] = [:]
            byAddress.reserveCapacity(entries.count)

            for entry in entries {
                let addrLower = entry.address.lowercased()
                let sysopLower = entry.sysopName.lowercased()
                let systemLower = entry.systemName.lowercased()
                let locLower = entry.location.lowercased()
                let flagsLower = entry.flags.lowercased()
                let searchBlob = "\(addrLower)\n\(sysopLower)\n\(systemLower)\n\(locLower)\n\(flagsLower)"

                let item = IndexedEntry(
                    entry: entry,
                    addressLower: addrLower,
                    sysopLower: sysopLower,
                    systemLower: systemLower,
                    searchBlob: searchBlob
                )
                indexed.append(item)
                byZone[entry.zone, default: []].append(item)
                rawByZone[entry.zone, default: []].append(entry)

                let key = AddressKey(zone: entry.zone, net: entry.net, node: entry.node, point: entry.point)
                if byAddress[key] == nil {
                    byAddress[key] = entry
                }
            }

            let sortedZones = byZone.keys.sorted()
            return NodelistIndex(
                entries: entries,
                indexedEntries: indexed,
                entriesByZone: byZone,
                rawEntriesByZone: rawByZone,
                zones: sortedZones,
                byAddress: byAddress
            )
        }
    }

    private static let htmlLinkRegexes: [NSRegularExpression] = {
        let patterns = [
            "href=[\"']([^\"']*/download/latest[^\"']*)[\"']",
            "href=[\"']([^\"']*/download/nodelist/[^\"']+)[\"']",
            "href=[\"']([^\"']*nodelist\\.[0-9zZ][0-9]{2}(?:\\.zip|\\.gz)?)[\"']",
            "href=[\"']([^\"']*NODELIST\\.[0-9zZ][0-9]{2}(?:\\.zip|\\.gz)?)[\"']"
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    }()

    private let directoryURL: URL
    private let rawFileURL: URL
    private let metadataFileURL: URL
    private let accessQueue = DispatchQueue(label: "com.asvcorp.Aftershock.NodelistManager")
    private let searchQueue = DispatchQueue(label: "com.asvcorp.Aftershock.NodelistManager.Search", qos: .userInitiated)
    private let session: URLSession
    private let logger: (String) -> Void

    private var cachedIndex: NodelistIndex?
    private var cachedMetadata: NodelistMetadata?
    private var hasLoadedMetadata: Bool = false
    private var _isUpdating: Bool = false
    private var lastAutoAttemptDate: Date?

    public var isUpdating: Bool {
        return accessQueue.sync { _isUpdating }
    }

    public var isLoadedInMemory: Bool {
        return accessQueue.sync { cachedIndex != nil }
    }

    public var isEnabled: Bool {
        return GlobalSettings.instance.currentNodelistEnabled
    }

    public var configuredFrequency: String {
        return GlobalSettings.instance.currentNodelistUpdateFrequency
    }

    public var configuredURL: String {
        return GlobalSettings.instance.currentNodelistURL
    }

    public var metadata: NodelistMetadata? {
        return accessQueue.sync {
            if hasLoadedMetadata {
                return cachedMetadata
            }
            let loaded = loadMetadataLocked()
            cachedMetadata = loaded
            hasLoadedMetadata = true
            return loaded
        }
    }

    public var nodeCount: Int {
        if let meta = metadata {
            return meta.nodeCount
        }
        return getEntries().count
    }

    public init(
        storageDirectory: URL? = nil,
        session: URLSession? = nil,
        logger: ((String) -> Void)? = nil
    ) {
        if let customDir = storageDirectory {
            self.directoryURL = customDir
        } else {
            self.directoryURL = MailStorage.shared.rootDirectory
                .appendingPathComponent("nodelist", isDirectory: true)
        }
        self.rawFileURL = self.directoryURL.appendingPathComponent("nodelist.raw", isDirectory: false)
        self.metadataFileURL = self.directoryURL.appendingPathComponent("nodelist_meta.json", isDirectory: false)
        if let customSession = session {
            self.session = customSession
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 60
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
        }
        self.logger = logger ?? { message in
            Logger.instance.log(message: message)
        }

        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true, attributes: nil)
    }

    // MARK: - Schedule & URL Resolution Helpers

    /// Returns true when a nodelist update is due based on the configured frequency (`daily`, `weekly`, `manual`).
    public static func isUpdateDue(
        frequency: String,
        lastUpdated: Date?,
        now: Date = Date()
    ) -> Bool {
        let interval: TimeInterval
        switch frequency.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "daily":
            interval = 24 * 60 * 60
        case "weekly":
            interval = 7 * 24 * 60 * 60
        default:
            return false
        }
        guard let last = lastUpdated else {
            return true
        }
        return now.timeIntervalSince(last) >= interval
    }

    /// Resolves a user-facing nodelist URL (such as `https://nodelist.fidonet.cc/nodelists`)
    /// to its direct latest-nodelist download endpoint.
    public static func resolveDownloadURL(from configuredURL: String) -> URL? {
        let trimmed = configuredURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? SettingsHelper.DEFAULT_NODELIST_URL : trimmed
        guard let url = URL(string: effective),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host?.lowercased() else {
            return nil
        }

        if host == "nodelist.fidonet.cc" {
            let normalizedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            if normalizedPath.isEmpty || normalizedPath == "nodelists" {
                var domain = "fidonet"
                if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let domainItem = components.queryItems?.first(where: { $0.name.lowercased() == "domain" }),
                   let value = domainItem.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty {
                    domain = value
                }
                var resolved = URLComponents()
                resolved.scheme = "https"
                resolved.host = "nodelist.fidonet.cc"
                resolved.path = "/download/latest"
                resolved.queryItems = [URLQueryItem(name: "domain", value: domain)]
                return resolved.url
            }
        }

        return url
    }

    /// Extracts a nodelist download link from an HTML archive page if the configured URL points to an HTML index.
    public static func extractNodelistLink(fromHTML html: String, baseURL: URL) -> URL? {
        let nsHTML = html as NSString
        let range = NSRange(location: 0, length: nsHTML.length)
        for regex in htmlLinkRegexes {
            if let match = regex.firstMatch(in: html, options: [], range: range), match.numberOfRanges >= 2 {
                let rawHref = nsHTML.substring(with: match.range(at: 1))
                    .replacingOccurrences(of: "&amp;", with: "&")
                if let candidate = URL(string: rawHref, relativeTo: baseURL)?.absoluteURL {
                    return candidate
                }
            }
        }
        return nil
    }

    /// Extracts and decodes raw text, PKZIP, or GZIP nodelist payloads.
    public static func decodePayload(_ data: Data, suggestedFilename: String? = nil) -> (text: String, filename: String)? {
        guard !data.isEmpty else { return nil }

        var payloadData = data
        var resolvedName = suggestedFilename ?? "nodelist"

        // Handle PKZIP archive (.zip / .zNN)
        if ZipBundleExtractor.isZipData(payloadData) {
            guard let entries = try? ZipBundleExtractor.extract(data: payloadData), !entries.isEmpty else {
                return nil
            }
            let preferred = entries.first(where: { $0.filename.lowercased().contains("nodelist") })
                ?? entries.max(by: { $0.data.count < $1.data.count })
            guard let chosen = preferred else { return nil }
            payloadData = chosen.data
            resolvedName = (chosen.filename as NSString).lastPathComponent
        } else if isGzipData(payloadData) {
            guard let decompressed = decompressGzip(payloadData) else {
                return nil
            }
            payloadData = decompressed
            if resolvedName.lowercased().hasSuffix(".gz") {
                resolvedName = String(resolvedName.dropLast(3))
            }
        }

        if let utf8 = String(data: payloadData, encoding: .utf8) {
            return (utf8, resolvedName)
        }
        if let latin1 = String(data: payloadData, encoding: .isoLatin1) {
            return (latin1, resolvedName)
        }
        let cp437 = FidoCodepage.cp437.decode(payloadData)
        return (cp437, resolvedName)
    }

    // MARK: - Querying & Lookup

    public func getEntries() -> [NodelistEntry] {
        return getOrLoadIndex().entries
    }

    public func availableZones() -> [Int] {
        return getOrLoadIndex().zones
    }

    public func find(byAddress address: String) -> NodelistEntry? {
        guard let target = try? FTNAddress(address: address) else { return nil }
        let index = getOrLoadIndex()
        // First try exact 4D match (including point if specified) in O(1)
        let exactKey = AddressKey(zone: target.zone, net: target.net, node: target.node, point: target.point)
        if let exact = index.byAddress[exactKey] {
            return exact
        }
        // Fallback: if searching for a point address (e.g. 2:292/140.1), match its boss node (2:292/140)
        if target.point > 0 {
            let bossKey = AddressKey(zone: target.zone, net: target.net, node: target.node, point: 0)
            return index.byAddress[bossKey]
        }
        return nil
    }

    public func search(query: String, zone: Int? = nil, limit: Int? = nil) -> [NodelistEntry] {
        let index = getOrLoadIndex()
        return performSearch(in: index, query: query, zone: zone, limit: limit)
    }

    /// Loads (if needed) and searches the nodelist on a background queue, delivering zones and matches on the main queue.
    public func searchAsync(
        query: String,
        zone: Int? = nil,
        limit: Int? = nil,
        completion: @escaping (_ zones: [Int], _ results: [NodelistEntry]) -> Void
    ) {
        searchQueue.async { [weak self] in
            guard let self = self else { return }
            let index = self.getOrLoadIndex()
            let results = self.performSearch(in: index, query: query, zone: zone, limit: limit)
            let zones = index.zones
            DispatchQueue.main.async {
                completion(zones, results)
            }
        }
    }

    /// Warms the in-memory nodelist index on a background queue if a cached nodelist exists on disk.
    public func preloadAsync() {
        guard !isLoadedInMemory, metadata != nil else { return }
        searchQueue.async { [weak self] in
            _ = self?.getOrLoadIndex()
        }
    }

    /// Searches nodelist entries for netmail recipient autocomplete, matching sysop name,
    /// FTN address, and BBS/system name (excluding noisy flag/phone matches) and ranking
    /// name matches highest.
    public func searchRecipients(query: String, limit: Int = 25) -> [NodelistEntry] {
        let index = getOrLoadIndex()
        return performRecipientSearch(in: index, query: query, limit: limit)
    }

    /// Asynchronous version of `searchRecipients(query:limit:)` delivering results on the main queue.
    public func searchRecipientsAsync(
        query: String,
        limit: Int = 25,
        completion: @escaping ([NodelistEntry]) -> Void
    ) {
        searchQueue.async { [weak self] in
            guard let self = self else { return }
            let index = self.getOrLoadIndex()
            let results = self.performRecipientSearch(in: index, query: query, limit: limit)
            DispatchQueue.main.async {
                completion(results)
            }
        }
    }

    private func performRecipientSearch(in index: NodelistIndex, query: String, limit: Int) -> [NodelistEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0, !index.indexedEntries.isEmpty else { return [] }

        let lowered = trimmed.lowercased()
        let tokens = lowered.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return [] }

        var ranked: [(tier: Int, entry: NodelistEntry)] = []

        for item in index.indexedEntries {
            let sysopLower = item.sysopLower.isEmpty ? "sysop" : item.sysopLower
            let allInSysop = tokens.allSatisfy { sysopLower.contains($0) }

            let tier: Int
            if allInSysop {
                if sysopLower == lowered {
                    tier = 0
                } else if sysopLower.hasPrefix(lowered) {
                    tier = 1
                } else if NodelistManager.matchesWordPrefixes(in: sysopLower, tokens: tokens) {
                    tier = 2
                } else {
                    tier = 3
                }
            } else {
                let matchesAll = tokens.allSatisfy { token in
                    sysopLower.contains(token)
                        || item.addressLower.contains(token)
                        || item.systemLower.contains(token)
                }
                guard matchesAll else { continue }

                if item.addressLower == lowered || (item.entry.point == 0 && lowered == "\(item.addressLower).0") {
                    tier = 0
                } else if item.addressLower.hasPrefix(lowered) || item.systemLower.hasPrefix(lowered) {
                    tier = 4
                } else {
                    tier = 5
                }
            }

            ranked.append((tier: tier, entry: item.entry))
        }

        ranked.sort { lhs, rhs in
            if lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }
            if lhs.entry.isDownOrHold != rhs.entry.isDownOrHold {
                return !lhs.entry.isDownOrHold
            }
            let cmp = lhs.entry.displaySysop.localizedCaseInsensitiveCompare(rhs.entry.displaySysop)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.entry.address < rhs.entry.address
        }

        if ranked.count > limit {
            return ranked.prefix(limit).map { $0.entry }
        }
        return ranked.map { $0.entry }
    }

    private static func matchesWordPrefixes(in text: String, tokens: [String]) -> Bool {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !words.isEmpty else { return false }
        return tokens.allSatisfy { token in
            words.contains(where: { $0.hasPrefix(token) })
        }
    }

    private func performSearch(in index: NodelistIndex, query: String, zone: Int?, limit: Int?) -> [NodelistEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            let baseRaw: [NodelistEntry]
            if let zone = zone {
                baseRaw = index.rawEntriesByZone[zone] ?? []
            } else {
                baseRaw = index.entries
            }
            if let limit = limit, baseRaw.count > limit {
                return Array(baseRaw.prefix(limit))
            }
            return baseRaw
        }

        let baseIndexed: [IndexedEntry]
        if let zone = zone {
            baseIndexed = index.entriesByZone[zone] ?? []
        } else {
            baseIndexed = index.indexedEntries
        }
        guard !baseIndexed.isEmpty else { return [] }

        let lowered = trimmed.lowercased()
        let tokens = lowered.split(whereSeparator: { $0.isWhitespace }).map(String.init)

        var exactMatches: [NodelistEntry] = []
        var prefixMatches: [NodelistEntry] = []
        var otherMatches: [NodelistEntry] = []

        if tokens.count == 1 {
            let token = tokens[0]
            for item in baseIndexed {
                guard item.searchBlob.contains(token) else { continue }
                if item.addressLower == lowered || (item.entry.point == 0 && lowered == "\(item.addressLower).0") {
                    exactMatches.append(item.entry)
                } else if item.addressLower.hasPrefix(lowered)
                            || item.sysopLower.hasPrefix(lowered)
                            || item.systemLower.hasPrefix(lowered) {
                    prefixMatches.append(item.entry)
                } else {
                    otherMatches.append(item.entry)
                }
            }
        } else {
            for item in baseIndexed {
                var matchedAll = true
                for token in tokens {
                    if !item.searchBlob.contains(token) {
                        matchedAll = false
                        break
                    }
                }
                guard matchedAll else { continue }

                if item.addressLower == lowered || (item.entry.point == 0 && lowered == "\(item.addressLower).0") {
                    exactMatches.append(item.entry)
                } else if item.addressLower.hasPrefix(lowered)
                            || item.sysopLower.hasPrefix(lowered)
                            || item.systemLower.hasPrefix(lowered) {
                    prefixMatches.append(item.entry)
                } else {
                    otherMatches.append(item.entry)
                }
            }
        }

        let combinedCount = exactMatches.count + prefixMatches.count + otherMatches.count
        var combined: [NodelistEntry] = []
        if let limit = limit, combinedCount > limit {
            combined.reserveCapacity(limit)
            for list in [exactMatches, prefixMatches, otherMatches] {
                for entry in list {
                    combined.append(entry)
                    if combined.count >= limit {
                        return combined
                    }
                }
            }
            return combined
        }

        combined.reserveCapacity(combinedCount)
        combined.append(contentsOf: exactMatches)
        combined.append(contentsOf: prefixMatches)
        combined.append(contentsOf: otherMatches)
        return combined
    }

    // MARK: - Local Import & Persistence

    @discardableResult
    public func importRawNodelist(data: Data, filename: String, sourceURL: String) throws -> NodelistMetadata {
        guard let decoded = NodelistManager.decodePayload(data, suggestedFilename: filename) else {
            throw NodelistError.parseFailed
        }
        let parsed = NodelistParser.parse(text: decoded.text)
        guard !parsed.entries.isEmpty else {
            throw NodelistError.parseFailed
        }

        let builtIndex = NodelistIndex.build(from: parsed.entries)
        let meta = NodelistMetadata(
            lastUpdated: Date(),
            sourceURL: sourceURL,
            filename: decoded.filename,
            headerSummary: parsed.headerSummary,
            nodeCount: parsed.entries.count
        )

        accessQueue.sync {
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true, attributes: nil)
            if let textData = decoded.text.data(using: .utf8) {
                try? textData.write(to: rawFileURL, options: .atomic)
            }
            if let metaData = try? JSONEncoder().encode(meta) {
                try? metaData.write(to: metadataFileURL, options: .atomic)
            }
            cachedIndex = builtIndex
            cachedMetadata = meta
            hasLoadedMetadata = true
        }

        postDidUpdateNotification()
        return meta
    }

    public func clearCache() {
        accessQueue.sync {
            try? FileManager.default.removeItem(at: rawFileURL)
            try? FileManager.default.removeItem(at: metadataFileURL)
            cachedIndex = .empty
            cachedMetadata = nil
            hasLoadedMetadata = true
        }
        postDidUpdateNotification()
    }

    // MARK: - Network Updating

    /// Checks whether automatic nodelist update is enabled and due (daily/weekly), and triggers an update if so.
    public func updateIfDue(
        force: Bool = false,
        completion: ((Result<NodelistMetadata, Error>?) -> Void)? = nil
    ) {
        guard isEnabled else {
            if let completion = completion {
                DispatchQueue.main.async { completion(nil) }
            }
            return
        }
        let freq = configuredFrequency
        let targetURL = configuredURL

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let currentMeta = self.metadata
            let now = Date()

            if !force {
                guard NodelistManager.isUpdateDue(frequency: freq, lastUpdated: currentMeta?.lastUpdated, now: now) else {
                    if let completion = completion {
                        DispatchQueue.main.async { completion(nil) }
                    }
                    return
                }
                // Avoid hammering the server on rapid app foreground transitions if an attempt just failed.
                let shouldSkipForCooldown: Bool = self.accessQueue.sync {
                    if let lastAttempt = self.lastAutoAttemptDate, now.timeIntervalSince(lastAttempt) < 15 * 60 {
                        return true
                    }
                    self.lastAutoAttemptDate = now
                    return false
                }
                if shouldSkipForCooldown {
                    if let completion = completion {
                        DispatchQueue.main.async { completion(nil) }
                    }
                    return
                }
            }

            self.updateNow(from: targetURL) { result in
                completion?(result)
            }
        }
    }

    /// Downloads, parses, and caches the latest nodelist from the configured URL (default: `https://nodelist.fidonet.cc/nodelists`).
    public func updateNow(
        from urlString: String? = nil,
        completion: ((Result<NodelistMetadata, Error>) -> Void)? = nil
    ) {
        let sourceString = (urlString ?? configuredURL).trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSource = sourceString.isEmpty ? SettingsHelper.DEFAULT_NODELIST_URL : sourceString

        guard let downloadURL = NodelistManager.resolveDownloadURL(from: effectiveSource) else {
            DispatchQueue.main.async {
                completion?(.failure(NodelistError.invalidURL))
            }
            return
        }

        let started: Bool = accessQueue.sync {
            if _isUpdating { return false }
            _isUpdating = true
            return true
        }
        guard started else {
            DispatchQueue.main.async {
                completion?(.failure(NodelistError.alreadyUpdating))
            }
            return
        }
        postStateChangedNotification()

        logger(String(
            format: NSLocalizedString("Nodelist: downloading latest nodelist from %@…", comment: ""),
            downloadURL.absoluteString
        ))
        fetchNodelistData(from: downloadURL, originalSource: effectiveSource, allowHTMLFallback: true) { [weak self] result in
            guard let self = self else { return }
            self.accessQueue.sync {
                self._isUpdating = false
            }
            self.postStateChangedNotification()

            switch result {
            case .success(let meta):
                self.logger(String(
                    format: NSLocalizedString("Nodelist: updated %@ (%d nodes)", comment: ""),
                    meta.filename,
                    meta.nodeCount
                ))
            case .failure(let error):
                self.logger(String(
                    format: NSLocalizedString("Nodelist: update failed — %@", comment: ""),
                    error.localizedDescription
                ))
            }

            DispatchQueue.main.async {
                completion?(result)
            }
        }
    }

    private func fetchNodelistData(
        from url: URL,
        originalSource: String,
        allowHTMLFallback: Bool,
        completion: @escaping (Result<NodelistMetadata, Error>) -> Void
    ) {
        var request = URLRequest(url: url)
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.7"
        request.setValue("AfterShock-iOS/\(version)", forHTTPHeaderField: "User-Agent")

        let task = session.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                completion(.failure(NodelistError.networkError(error.localizedDescription)))
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                completion(.failure(NodelistError.httpError(http.statusCode)))
                return
            }
            guard let data = data, !data.isEmpty else {
                completion(.failure(NodelistError.emptyResponse))
                return
            }

            let contentType = ((response as? HTTPURLResponse)?.allHeaderFields["Content-Type"] as? String ?? "").lowercased()
            let suggestedName = self.extractFilename(from: response, fallbackURL: url)

            // If the URL returned an HTML index page, follow the discovered nodelist download link once.
            if allowHTMLFallback,
               (contentType.contains("text/html") || self.looksLikeHTML(data)),
               let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
               let nextURL = NodelistManager.extractNodelistLink(fromHTML: html, baseURL: url),
               let nextScheme = nextURL.scheme?.lowercased(),
               (nextScheme == "http" || nextScheme == "https"),
               nextURL != url {
                self.fetchNodelistData(from: nextURL, originalSource: originalSource, allowHTMLFallback: false, completion: completion)
                return
            }

            do {
                let meta = try self.importRawNodelist(data: data, filename: suggestedName, sourceURL: originalSource)
                completion(.success(meta))
            } catch {
                completion(.failure(error))
            }
        }
        task.resume()
    }

    private func extractFilename(from response: URLResponse?, fallbackURL: URL) -> String {
        if let http = response as? HTTPURLResponse {
            for (key, value) in http.allHeaderFields {
                if String(describing: key).lowercased() == "content-disposition",
                   let disposition = value as? String {
                    if let range = disposition.range(of: "filename=", options: .caseInsensitive) {
                        let raw = disposition[range.upperBound...]
                            .split(separator: ";").first ?? ""
                        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                        if !cleaned.isEmpty {
                            return cleaned
                        }
                    }
                }
            }
        }
        if let suggested = response?.suggestedFilename, !suggested.isEmpty, suggested != "latest" {
            return suggested
        }
        let last = fallbackURL.lastPathComponent
        return last.isEmpty || last == "latest" ? "nodelist" : last
    }

    private func looksLikeHTML(_ data: Data) -> Bool {
        let prefixData = data.prefix(256)
        guard let prefix = String(data: prefixData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html")
    }

    // MARK: - Disk Loading Helpers

    private func getOrLoadIndex() -> NodelistIndex {
        if let cached: NodelistIndex = accessQueue.sync(execute: { cachedIndex }) {
            return cached
        }
        // Parse and index outside accessQueue so status checks (isUpdating, metadata) never stall.
        let built: NodelistIndex
        if let data = try? Data(contentsOf: rawFileURL),
           let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            let parsed = NodelistParser.parse(text: text)
            built = NodelistIndex.build(from: parsed.entries)
        } else {
            built = .empty
        }
        return accessQueue.sync {
            if let existing = cachedIndex {
                return existing
            }
            cachedIndex = built
            return built
        }
    }

    private func loadMetadataLocked() -> NodelistMetadata? {
        guard let data = try? Data(contentsOf: metadataFileURL),
              let meta = try? JSONDecoder().decode(NodelistMetadata.self, from: data) else {
            return nil
        }
        return meta
    }

    private func postDidUpdateNotification() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NodelistManager.didUpdateNotification, object: nil)
        }
    }

    private func postStateChangedNotification() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NodelistManager.stateChangedNotification, object: nil)
        }
    }

    // MARK: - GZIP Decompression Helper (RFC 1952)

    private static func isGzipData(_ data: Data) -> Bool {
        guard data.count >= 18 else { return false }
        return data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
    }

    private static func decompressGzip(_ rawData: Data) -> Data? {
        #if canImport(Compression)
        let data = rawData.startIndex == 0 ? rawData : Data(rawData)
        guard data.count >= 18, data[0] == 0x1F, data[1] == 0x8B, data[2] == 0x08 else {
            return nil
        }
        let flags = data[3]
        var offset = 10

        // FEXTRA
        if (flags & 0x04) != 0 {
            guard offset + 2 <= data.count else { return nil }
            let xlen = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            guard xlen >= 0, offset + 2 + xlen <= data.count else { return nil }
            offset += 2 + xlen
        }
        // FNAME
        if (flags & 0x08) != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            guard offset < data.count else { return nil }
            offset += 1
        }
        // FCOMMENT
        if (flags & 0x10) != 0 {
            while offset < data.count && data[offset] != 0 { offset += 1 }
            guard offset < data.count else { return nil }
            offset += 1
        }
        // FHCRC
        if (flags & 0x02) != 0 {
            guard offset + 2 <= data.count else { return nil }
            offset += 2
        }

        guard offset < data.count - 8 else { return nil }
        let deflated = data.subdata(in: offset..<(data.count - 8))

        let dummyPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummyPtr.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummyPtr,
            dst_size: 0,
            src_ptr: UnsafePointer(dummyPtr),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 65536
        let maxDecompressedBytes = 64 * 1024 * 1024
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuffer.deallocate() }

        var output = Data()
        let ok: Bool = deflated.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            stream.src_ptr = base
            stream.src_size = deflated.count

            while true {
                stream.dst_ptr = dstBuffer
                stream.dst_size = chunkSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > maxDecompressedBytes {
                        return false
                    }
                    output.append(dstBuffer, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    return true
                }
                if status == COMPRESSION_STATUS_ERROR || (produced == 0 && stream.src_size == 0) {
                    return false
                }
            }
        }
        return ok ? output : nil
        #else
        return nil
        #endif
    }
}
