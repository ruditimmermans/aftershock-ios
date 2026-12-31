//
//  NetmailRecipientLookup.swift
//  Aftershock
//
//  Combined Address Book + Nodelist recipient autocomplete engine for Netmail composing.
//

import Foundation

public enum NetmailRecipientSource: Equatable {
    case addressBook
    case nodelist
}

public struct NetmailRecipientSuggestion: Equatable {
    public let name: String
    public let address: String
    public let systemName: String
    public let detail: String
    public let source: NetmailRecipientSource
    public let isDownOrHold: Bool

    public init(
        name: String,
        address: String,
        systemName: String = "",
        detail: String = "",
        source: NetmailRecipientSource,
        isDownOrHold: Bool = false
    ) {
        self.name = name
        self.address = address
        self.systemName = systemName
        self.detail = detail
        self.source = source
        self.isDownOrHold = isDownOrHold
    }
}

public struct NetmailRecipientSearchResult: Equatable {
    public let addressBookMatches: [NetmailRecipientSuggestion]
    public let nodelistMatches: [NetmailRecipientSuggestion]

    public static let empty = NetmailRecipientSearchResult(
        addressBookMatches: [],
        nodelistMatches: []
    )

    public init(
        addressBookMatches: [NetmailRecipientSuggestion],
        nodelistMatches: [NetmailRecipientSuggestion]
    ) {
        self.addressBookMatches = addressBookMatches
        self.nodelistMatches = nodelistMatches
    }

    public var allMatches: [NetmailRecipientSuggestion] {
        return addressBookMatches + nodelistMatches
    }

    public var isEmpty: Bool {
        return addressBookMatches.isEmpty && nodelistMatches.isEmpty
    }
}

public final class NetmailRecipientLookup {

    public static let defaultAddressBookLimit = 15
    public static let defaultNodelistLimit = 20

    private struct DeduplicationKey: Hashable {
        let normalizedName: String
        let canonicalAddress: String
    }

    private let addressBook: AddressBookStorage
    private let nodelistManager: NodelistManager

    public init(
        addressBook: AddressBookStorage = .shared,
        nodelistManager: NodelistManager = .shared
    ) {
        self.addressBook = addressBook
        self.nodelistManager = nodelistManager
    }

    public func preloadNodelistIfNeeded() {
        nodelistManager.preloadAsync()
    }

    /// Synchronous combined lookup across the local Address Book and cached Nodelist.
    /// Address Book contacts are prioritized first; exact duplicates (same name and 4D FTN address)
    /// are omitted from Nodelist results.
    public func search(
        query: String,
        addressBookLimit: Int = NetmailRecipientLookup.defaultAddressBookLimit,
        nodelistLimit: Int = NetmailRecipientLookup.defaultNodelistLimit
    ) -> NetmailRecipientSearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        let abMatches = searchAddressBook(query: trimmed, limit: addressBookLimit)
        let fetchLimit = nodelistLimit > 0 ? nodelistLimit + abMatches.count : 0
        let rawNodelist = fetchLimit > 0
            ? nodelistManager.searchRecipients(query: trimmed, limit: fetchLimit)
            : []
        let nlMatches = NetmailRecipientLookup.buildDeduplicatedNodelistSuggestions(
            from: rawNodelist,
            excluding: abMatches,
            limit: nodelistLimit
        )

        return NetmailRecipientSearchResult(
            addressBookMatches: abMatches,
            nodelistMatches: nlMatches
        )
    }

    /// Asynchronous combined lookup across the local Address Book and cached Nodelist,
    /// delivering results on the main queue.
    public func searchAsync(
        query: String,
        addressBookLimit: Int = NetmailRecipientLookup.defaultAddressBookLimit,
        nodelistLimit: Int = NetmailRecipientLookup.defaultNodelistLimit,
        completion: @escaping (NetmailRecipientSearchResult) -> Void
    ) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            DispatchQueue.main.async {
                completion(.empty)
            }
            return
        }

        let abMatches = searchAddressBook(query: trimmed, limit: addressBookLimit)
        guard nodelistLimit > 0 else {
            DispatchQueue.main.async {
                completion(NetmailRecipientSearchResult(
                    addressBookMatches: abMatches,
                    nodelistMatches: []
                ))
            }
            return
        }

        let fetchLimit = nodelistLimit + abMatches.count
        nodelistManager.searchRecipientsAsync(query: trimmed, limit: fetchLimit) { rawNodelist in
            let nlMatches = NetmailRecipientLookup.buildDeduplicatedNodelistSuggestions(
                from: rawNodelist,
                excluding: abMatches,
                limit: nodelistLimit
            )
            completion(NetmailRecipientSearchResult(
                addressBookMatches: abMatches,
                nodelistMatches: nlMatches
            ))
        }
    }

    // MARK: - Private Helpers

    private func searchAddressBook(query: String, limit: Int) -> [NetmailRecipientSuggestion] {
        guard limit > 0 else { return [] }
        let entries = addressBook.getEntries()
        guard !entries.isEmpty else { return [] }

        let lowered = query.lowercased()
        let tokens = lowered.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return [] }

        var ranked: [(tier: Int, entry: AddressBookEntry)] = []

        for entry in entries {
            let nameLower = entry.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let addrLower = entry.displayAddress.lowercased()
            let rawAddrLower = entry.ftnAddress.lowercased()
            let systemLower = entry.systemName.lowercased()
            let notesLower = entry.notes.lowercased()

            let allInName = tokens.allSatisfy { nameLower.contains($0) }
            let tier: Int
            if allInName {
                if nameLower == lowered {
                    tier = 0
                } else if nameLower.hasPrefix(lowered) {
                    tier = 1
                } else if NetmailRecipientLookup.matchesWordPrefixes(in: nameLower, tokens: tokens) {
                    tier = 2
                } else {
                    tier = 3
                }
            } else {
                let matchesAll = tokens.allSatisfy { token in
                    nameLower.contains(token)
                        || addrLower.contains(token)
                        || rawAddrLower.contains(token)
                        || systemLower.contains(token)
                        || notesLower.contains(token)
                }
                guard matchesAll else { continue }

                if addrLower == lowered || rawAddrLower == lowered {
                    tier = 0
                } else if addrLower.hasPrefix(lowered) || systemLower.hasPrefix(lowered) {
                    tier = 4
                } else {
                    tier = 5
                }
            }

            ranked.append((tier: tier, entry: entry))
        }

        ranked.sort { lhs, rhs in
            if lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }
            let cmp = lhs.entry.name.localizedCaseInsensitiveCompare(rhs.entry.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.entry.displayAddress < rhs.entry.displayAddress
        }

        let limited = ranked.count > limit ? Array(ranked.prefix(limit)) : ranked
        return limited.map { NetmailRecipientLookup.makeSuggestion(from: $0.entry) }
    }

    private static func buildDeduplicatedNodelistSuggestions(
        from entries: [NodelistEntry],
        excluding addressBookSuggestions: [NetmailRecipientSuggestion],
        limit: Int
    ) -> [NetmailRecipientSuggestion] {
        guard limit > 0, !entries.isEmpty else { return [] }

        var seen = Set<DeduplicationKey>()
        seen.reserveCapacity(addressBookSuggestions.count + limit)
        for existing in addressBookSuggestions {
            seen.insert(deduplicationKey(name: existing.name, address: existing.address))
        }

        var results: [NetmailRecipientSuggestion] = []
        results.reserveCapacity(min(limit, entries.count))

        for entry in entries {
            let suggestion = makeSuggestion(from: entry)
            let key = deduplicationKey(name: suggestion.name, address: suggestion.address)
            if seen.insert(key).inserted {
                results.append(suggestion)
                if results.count >= limit {
                    break
                }
            }
        }

        return results
    }

    private static func makeSuggestion(from entry: AddressBookEntry) -> NetmailRecipientSuggestion {
        let badge = entry.isPoint
            ? NSLocalizedString("Point", comment: "")
            : NSLocalizedString("Node", comment: "")
        var detailParts: [String] = ["[\(badge)]"]
        if !entry.systemName.isEmpty {
            detailParts.append(entry.systemName)
        }
        if !entry.notes.isEmpty {
            detailParts.append(entry.notes)
        }
        return NetmailRecipientSuggestion(
            name: entry.name,
            address: entry.displayAddress,
            systemName: entry.systemName,
            detail: detailParts.joined(separator: " • "),
            source: .addressBook,
            isDownOrHold: false
        )
    }

    private static func makeSuggestion(from entry: NodelistEntry) -> NetmailRecipientSuggestion {
        var detailParts: [String] = []
        if !entry.keyword.isEmpty {
            detailParts.append("[\(entry.keyword)]")
        }
        if !entry.systemName.isEmpty {
            detailParts.append(entry.systemName)
        }
        if !entry.location.isEmpty {
            detailParts.append(entry.location)
        }
        return NetmailRecipientSuggestion(
            name: entry.displaySysop,
            address: entry.address,
            systemName: entry.systemName,
            detail: detailParts.joined(separator: " • "),
            source: .nodelist,
            isDownOrHold: entry.isDownOrHold
        )
    }

    private static func deduplicationKey(name: String, address: String) -> DeduplicationKey {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonicalAddress: String
        if let parsed = try? FTNAddress(address: address) {
            canonicalAddress = parsed.string4D.lowercased()
        } else {
            canonicalAddress = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return DeduplicationKey(normalizedName: normalizedName, canonicalAddress: canonicalAddress)
    }

    private static func matchesWordPrefixes(in text: String, tokens: [String]) -> Bool {
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard !words.isEmpty else { return false }
        return tokens.allSatisfy { token in
            words.contains(where: { $0.hasPrefix(token) })
        }
    }
}
