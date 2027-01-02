//
//  MailStorage.swift
//  Aftershock
//
//  Manages FidoNet spool directories (inbound, outbound, bad, files) and persistent
//  area/message storage with MSGID deduplication and per-area retention limits.
//

import Foundation

public struct StoredMessage: Codable, Equatable {
    public let id: String
    public let areaTag: String
    public let originalAreaTag: String?
    public let fromName: String
    public let toName: String
    public let fromAddress: String
    public let toAddress: String
    public let subject: String
    public let date: Date
    public let dateString: String
    public let receivedDate: Date?
    public let body: String
    public let kludges: [String]
    public let msgId: String?
    public let replyId: String?
    public var isRead: Bool
    public var isOutbound: Bool
    public var isSent: Bool
    public let attributesRaw: UInt16

    public init(
        id: String = UUID().uuidString,
        areaTag: String,
        originalAreaTag: String? = nil,
        fromName: String,
        toName: String,
        fromAddress: String,
        toAddress: String,
        subject: String,
        date: Date,
        dateString: String,
        receivedDate: Date? = nil,
        body: String,
        kludges: [String],
        msgId: String?,
        replyId: String?,
        isRead: Bool = false,
        isOutbound: Bool = false,
        isSent: Bool = false,
        attributesRaw: UInt16 = 0
    ) {
        self.id = id
        self.areaTag = areaTag
        self.originalAreaTag = originalAreaTag
        self.fromName = fromName
        self.toName = toName
        self.fromAddress = fromAddress
        self.toAddress = toAddress
        self.subject = subject
        self.date = date
        self.dateString = dateString
        self.receivedDate = receivedDate
        self.body = body
        self.kludges = kludges
        self.msgId = msgId
        self.replyId = replyId
        self.isRead = isRead
        self.isOutbound = isOutbound
        self.isSent = isSent
        self.attributesRaw = attributesRaw
    }

    public var effectiveReceivedDate: Date {
        return receivedDate ?? date
    }

    public var dedupKey: String {
        if let mid = msgId {
            let trimmed = mid.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, let parsedAddr = try? FTNAddress(address: String(parts[0])) {
                    let serial = parts.dropFirst().joined(separator: " ").lowercased()
                    return "msgid:\(parsedAddr.string4D.lowercased()) \(serial)"
                }
                return "msgid:\(trimmed.lowercased())"
            }
        }
        return "hash:\(areaTag.uppercased())|\(fromAddress)|\(fromName)|\(toName)|\(dateString)|\(subject)"
    }
}

public struct MessageArea: Codable, Equatable {
    public let tag: String
    public var totalCount: Int
    public var unreadCount: Int
    public var lastMessageDate: Date?
    public var areaDescription: String

    public var isNetmail: Bool {
        return tag.uppercased() == MailStorage.netmailTag
    }

    public var isSentNetmail: Bool {
        return tag.uppercased() == MailStorage.sentNetmailTag
    }

    public var isNetmailFolder: Bool {
        return isNetmail || isSentNetmail
    }

    public var isDuplicates: Bool {
        return tag.uppercased() == MailStorage.duplicateEchomailTag
    }

    public var isSystemFolder: Bool {
        return isNetmail || isSentNetmail || isDuplicates
    }

    public init(
        tag: String,
        totalCount: Int = 0,
        unreadCount: Int = 0,
        lastMessageDate: Date? = nil,
        areaDescription: String = ""
    ) {
        self.tag = tag.uppercased()
        self.totalCount = totalCount
        self.unreadCount = unreadCount
        self.lastMessageDate = lastMessageDate
        self.areaDescription = areaDescription
    }

    private enum CodingKeys: String, CodingKey {
        case tag
        case totalCount
        case unreadCount
        case lastMessageDate
        case areaDescription
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tag = try container.decode(String.self, forKey: .tag).uppercased()
        self.totalCount = try container.decodeIfPresent(Int.self, forKey: .totalCount) ?? 0
        self.unreadCount = try container.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
        self.lastMessageDate = try container.decodeIfPresent(Date.self, forKey: .lastMessageDate)
        self.areaDescription = try container.decodeIfPresent(String.self, forKey: .areaDescription) ?? ""
    }
}

public struct MailCleanupScope: OptionSet, Equatable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// All regular Echomail areas as well as the `DUPLICATES` folder.
    public static let echomail = MailCleanupScope(rawValue: 1 << 0)
    /// Both `NETMAIL` (inbox) and `SENT_NETMAIL` folders.
    public static let netmail = MailCleanupScope(rawValue: 1 << 1)
    public static let all: MailCleanupScope = [.echomail, .netmail]
}

public struct MailCleanupResult: Equatable {
    public let echomailAreasRemoved: Int
    public let duplicatesRemoved: Int
    public let inboxNetmailRemoved: Int
    public let sentNetmailRemoved: Int

    public var echomailRemoved: Int {
        return echomailAreasRemoved + duplicatesRemoved
    }

    public var netmailRemoved: Int {
        return inboxNetmailRemoved + sentNetmailRemoved
    }

    public var totalRemoved: Int {
        return echomailRemoved + netmailRemoved
    }

    public init(
        echomailAreasRemoved: Int = 0,
        duplicatesRemoved: Int = 0,
        inboxNetmailRemoved: Int = 0,
        sentNetmailRemoved: Int = 0
    ) {
        self.echomailAreasRemoved = echomailAreasRemoved
        self.duplicatesRemoved = duplicatesRemoved
        self.inboxNetmailRemoved = inboxNetmailRemoved
        self.sentNetmailRemoved = sentNetmailRemoved
    }
}

public class MailStorage {

    public static let shared = MailStorage()
    public static let didUpdateNotification = Notification.Name("AftershockMailStorageDidUpdate")
    public static let updatedAreaTagUserInfoKey = "areaTag"
    public static let netmailTag = "NETMAIL"
    public static let sentNetmailTag = "SENT_NETMAIL"
    public static let duplicateEchomailTag = "DUPLICATES"

    public let rootDirectory: URL
    public let inboundDirectory: URL
    public let outboundDirectory: URL
    public let badDirectory: URL
    public let filesDirectory: URL
    public let msgbaseDirectory: URL

    private let accessQueue = DispatchQueue(label: "com.asvcorp.Aftershock.MailStorage")
    private let persistenceQueue = DispatchQueue(label: "com.asvcorp.Aftershock.MailStorage.Persistence", qos: .utility)
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var cachedAreas: [MessageArea]?
    private var cachedMessagesByArea: [String: [StoredMessage]] = [:]
    private var areaURLCache: [String: URL] = [:]
    private var dirtyAreas = Set<String>()
    private var deletedAreas = Set<String>()
    private var areasMetadataDirty = false

    public init(rootDirectory: URL? = nil) {
        if let customRoot = rootDirectory {
            self.rootDirectory = customRoot
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootDirectory = appSupport.appendingPathComponent("Aftershock", isDirectory: true)
        }

        self.inboundDirectory = self.rootDirectory.appendingPathComponent("inbound", isDirectory: true)
        self.outboundDirectory = self.rootDirectory.appendingPathComponent("outbound", isDirectory: true)
        self.badDirectory = self.rootDirectory.appendingPathComponent("bad", isDirectory: true)
        self.filesDirectory = self.rootDirectory.appendingPathComponent("files", isDirectory: true)
        self.msgbaseDirectory = self.rootDirectory.appendingPathComponent("msgbase", isDirectory: true)

        self.encoder = JSONEncoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601

        createDirectoriesIfNeeded()
        ensureNetmailAreasExistAndMigrate()
    }

    private func createDirectoriesIfNeeded() {
        let dirs = [rootDirectory, inboundDirectory, outboundDirectory, badDirectory, filesDirectory, msgbaseDirectory]
        for dir in dirs {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        }
    }

    /// Ensures any queued asynchronous message/area writes are flushed to disk.
    public func flushPendingWrites() {
        persistenceQueue.sync {
            self.flushDirtyStateOnPersistenceQueue()
        }
    }

    private func ensureNetmailAreasExistAndMigrate() {
        var needsSyncFlush = false
        accessQueue.sync {
            var areas = loadAreasLocked()
            var areasModified = false

            if !areas.contains(where: { $0.tag == MailStorage.netmailTag }) {
                areas.insert(MessageArea(tag: MailStorage.netmailTag), at: 0)
                areasModified = true
            }
            if !areas.contains(where: { $0.tag == MailStorage.sentNetmailTag }) {
                areas.append(MessageArea(tag: MailStorage.sentNetmailTag))
                areasModified = true
            }
            if !areas.contains(where: { $0.tag == MailStorage.duplicateEchomailTag }) {
                areas.append(MessageArea(tag: MailStorage.duplicateEchomailTag))
                areasModified = true
            }

            // Migrate any previously stored outbound Netmail messages into the dedicated SENT_NETMAIL folder.
            let netmailCount = areas.first(where: { $0.tag == MailStorage.netmailTag })?.totalCount ?? 0
            if netmailCount > 0 || fileManager.fileExists(atPath: messagesFileURL(forArea: MailStorage.netmailTag).path) {
                let netmailMessages = loadMessagesLocked(forArea: MailStorage.netmailTag)
                let outboundInNetmail = netmailMessages.filter { $0.isOutbound }
                if !outboundInNetmail.isEmpty {
                    let remainingInbound = sortMessagesNewestFirst(netmailMessages.filter { !$0.isOutbound })
                    var sentMessages = loadMessagesLocked(forArea: MailStorage.sentNetmailTag)
                    var seenKeys = Set(sentMessages.map { $0.dedupKey })

                    for msg in outboundInNetmail {
                        let migrated = StoredMessage(
                            id: msg.id,
                            areaTag: MailStorage.sentNetmailTag,
                            fromName: msg.fromName,
                            toName: msg.toName,
                            fromAddress: msg.fromAddress,
                            toAddress: msg.toAddress,
                            subject: msg.subject,
                            date: msg.date,
                            dateString: msg.dateString,
                            receivedDate: msg.receivedDate,
                            body: msg.body,
                            kludges: msg.kludges,
                            msgId: msg.msgId,
                            replyId: msg.replyId,
                            isRead: true,
                            isOutbound: true,
                            isSent: msg.isSent,
                            attributesRaw: msg.attributesRaw
                        )
                        let key = migrated.dedupKey
                        if !seenKeys.contains(key) {
                            seenKeys.insert(key)
                            sentMessages.append(migrated)
                        }
                    }
                    sentMessages = sortMessagesNewestFirst(sentMessages)

                    cachedMessagesByArea[MailStorage.netmailTag] = remainingInbound
                    cachedMessagesByArea[MailStorage.sentNetmailTag] = sentMessages
                    dirtyAreas.insert(MailStorage.netmailTag)
                    dirtyAreas.insert(MailStorage.sentNetmailTag)
                    updateAreaMetadata(&areas, tag: MailStorage.netmailTag, messages: remainingInbound)
                    updateAreaMetadata(&areas, tag: MailStorage.sentNetmailTag, messages: sentMessages)
                    areasModified = true
                }
            }

            let sorted = sortAreas(areas)
            cachedAreas = sorted
            if areasModified {
                areasMetadataDirty = true
                needsSyncFlush = true
            }
        }
        if needsSyncFlush {
            flushPendingWrites()
        }
    }

    // MARK: - Spool Directories (Inbound / Outbound / Bad / Files)

    public func listInboundFiles() -> [URL] {
        return listRegularFiles(in: inboundDirectory)
    }

    public func listOutboundFiles() -> [URL] {
        return listRegularFiles(in: outboundDirectory)
    }

    public func outboundCount() -> Int {
        return listOutboundFiles().count
    }

    public func inboundCount() -> Int {
        return listInboundFiles().count
    }

    private func listRegularFiles(in directory: URL) -> [URL] {
        guard let items = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items.filter { url in
            let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            return isRegular && !url.lastPathComponent.hasSuffix(".tmp")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Writes an outbound packet file atomically into the outbound spool directory.
    @discardableResult
    public func writeOutboundFile(data: Data, filename: String) throws -> URL {
        let safeName = sanitizeFilename(filename)
        let destURL = outboundDirectory.appendingPathComponent(safeName)
        try data.write(to: destURL, options: .atomic)
        postUpdateNotification()
        return destURL
    }

    /// Writes an inbound file atomically into the inbound spool directory (avoiding collisions).
    @discardableResult
    public func saveInboundFile(data: Data, filename: String) throws -> URL {
        let safeName = sanitizeFilename(filename)
        let destURL = uniqueFileURL(in: inboundDirectory, preferredName: safeName)
        try data.write(to: destURL, options: .atomic)
        postUpdateNotification()
        return destURL
    }

    /// Moves a temporary received file into the inbound directory.
    @discardableResult
    public func moveIntoInbound(from tempURL: URL, filename: String) throws -> URL {
        let safeName = sanitizeFilename(filename)
        let destURL = uniqueFileURL(in: inboundDirectory, preferredName: safeName)
        try fileManager.moveItem(at: tempURL, to: destURL)
        postUpdateNotification()
        return destURL
    }

    public func removeOutboundFile(at url: URL) {
        try? fileManager.removeItem(at: url)
        postUpdateNotification()
    }

    public func moveToBad(from url: URL) {
        let dest = uniqueFileURL(in: badDirectory, preferredName: url.lastPathComponent)
        do {
            try fileManager.moveItem(at: url, to: dest)
        } catch {
            try? fileManager.removeItem(at: url)
        }
    }

    public func moveToFiles(from url: URL) {
        let dest = uniqueFileURL(in: filesDirectory, preferredName: url.lastPathComponent)
        do {
            try fileManager.moveItem(at: url, to: dest)
        } catch {
            try? fileManager.removeItem(at: url)
        }
    }

    public func temporaryInboundURL(for filename: String) -> URL {
        let safe = sanitizeFilename(filename)
        return inboundDirectory.appendingPathComponent("\(safe).\(UUID().uuidString.prefix(8)).tmp")
    }

    private func sanitizeFilename(_ name: String) -> String {
        let normalizedSlashes = name.replacingOccurrences(of: "\\", with: "/")
        let base = (normalizedSlashes as NSString).lastPathComponent
        let cleaned = base.replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "unnamed.pkt"
        }
        return cleaned
    }

    private func uniqueFileURL(in directory: URL, preferredName: String) -> URL {
        var candidate = directory.appendingPathComponent(preferredName)
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }
        let stem = (preferredName as NSString).deletingPathExtension
        let ext = (preferredName as NSString).pathExtension
        var counter = 1
        while fileManager.fileExists(atPath: candidate.path) {
            let newName = ext.isEmpty ? "\(stem)_\(counter)" : "\(stem)_\(counter).\(ext)"
            candidate = directory.appendingPathComponent(newName)
            counter += 1
        }
        return candidate
    }

    // MARK: - Areas & Messages

    public func getAreas() -> [MessageArea] {
        return accessQueue.sync {
            return loadAreasLocked()
        }
    }

    @discardableResult
    public func ensureAreaExists(tag: String, description: String = "") -> MessageArea {
        let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let finalTag = normalized.isEmpty ? MailStorage.netmailTag : normalized
        let trimmedDesc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        var modified = false
        let area: MessageArea = accessQueue.sync {
            var areas = loadAreasLocked()
            if let idx = areas.firstIndex(where: { $0.tag == finalTag }) {
                if !trimmedDesc.isEmpty && areas[idx].areaDescription != trimmedDesc {
                    areas[idx].areaDescription = trimmedDesc
                    cachedAreas = sortAreas(areas)
                    areasMetadataDirty = true
                    modified = true
                }
                return areas[idx]
            }
            let created = MessageArea(tag: finalTag, areaDescription: trimmedDesc)
            areas.append(created)
            cachedAreas = sortAreas(areas)
            deletedAreas.remove(finalTag)
            areasMetadataDirty = true
            modified = true
            return created
        }
        if modified {
            scheduleAsyncPersistence()
            postUpdateNotification(areaTag: finalTag)
        }
        return area
    }

    public func updateAreaDescription(tag: String, description: String) {
        let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let trimmedDesc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        var modified = false
        accessQueue.sync {
            var areas = loadAreasLocked()
            if let idx = areas.firstIndex(where: { $0.tag == normalized }) {
                if areas[idx].areaDescription != trimmedDesc {
                    areas[idx].areaDescription = trimmedDesc
                    cachedAreas = sortAreas(areas)
                    areasMetadataDirty = true
                    modified = true
                }
            }
        }
        if modified {
            scheduleAsyncPersistence()
            postUpdateNotification(areaTag: normalized)
        }
    }

    public func totalUnreadCounts() -> (netmail: Int, echoes: Int) {
        return accessQueue.sync {
            let areas = loadAreasLocked()
            var netmailUnread = 0
            var echoesUnread = 0
            for area in areas {
                if area.isNetmail {
                    netmailUnread += area.unreadCount
                } else if !area.isSentNetmail && !area.isDuplicates {
                    echoesUnread += area.unreadCount
                }
            }
            return (netmailUnread, echoesUnread)
        }
    }

    /// Counts unread inbound messages across non-system echo areas that satisfy `predicate`.
    /// Only inspects areas with `unreadCount > 0` to avoid unnecessary disk reads.
    public func unreadEchoMessageCount(matching predicate: (StoredMessage) -> Bool) -> Int {
        return accessQueue.sync {
            let areas = loadAreasLocked()
            var count = 0
            for area in areas where !area.isSystemFolder && area.unreadCount > 0 {
                let messages = loadMessagesLocked(forArea: area.tag)
                for msg in messages where !msg.isRead && !msg.isOutbound {
                    if predicate(msg) {
                        count += 1
                    }
                }
            }
            return count
        }
    }

    public func getMessages(inArea tag: String) -> [StoredMessage] {
        let normalized = tag.uppercased()
        return accessQueue.sync {
            return loadMessagesLocked(forArea: normalized)
        }
    }

    /// Loads messages for an area without blocking the calling thread when a cold disk read is needed.
    public func getMessagesAsync(inArea tag: String, completion: @escaping ([StoredMessage]) -> Void) {
        let normalized = tag.uppercased()
        if let cached: [StoredMessage] = accessQueue.sync(execute: { cachedMessagesByArea[normalized] }) {
            if Thread.isMainThread {
                completion(cached)
            } else {
                DispatchQueue.main.async {
                    completion(cached)
                }
            }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let loaded = self.getMessages(inArea: normalized)
            DispatchQueue.main.async {
                completion(loaded)
            }
        }
    }

    public struct MessageInsertResult {
        public let insertedCount: Int
        public let keptMessages: [StoredMessage]

        public init(insertedCount: Int, keptMessages: [StoredMessage]) {
            self.insertedCount = insertedCount
            self.keptMessages = keptMessages
        }
    }

    /// Inserts messages into an area with deduplication and max-messages pruning.
    /// Duplicate echo-mails are moved into the dedicated `DUPLICATES` folder.
    /// Returns the number of newly inserted (non-duplicate) messages.
    @discardableResult
    public func addMessages(_ newMessages: [StoredMessage], maxMessagesPerArea: Int = SettingsHelper.DEFAULT_MAX_MESSAGES) -> Int {
        return addMessagesDetailed(newMessages, maxMessagesPerArea: maxMessagesPerArea).insertedCount
    }

    /// Inserts messages into an area with deduplication and max-messages pruning.
    /// Duplicate echo-mails are moved into the dedicated `DUPLICATES` folder.
    /// Returns the newly inserted (non-duplicate) messages that were kept in storage.
    @discardableResult
    public func addMessagesReturningInserted(_ newMessages: [StoredMessage], maxMessagesPerArea: Int = SettingsHelper.DEFAULT_MAX_MESSAGES) -> [StoredMessage] {
        return addMessagesDetailed(newMessages, maxMessagesPerArea: maxMessagesPerArea).keptMessages
    }

    /// Inserts messages into an area with deduplication and max-messages pruning.
    /// Duplicate echo-mails are moved into the dedicated `DUPLICATES` folder.
    /// Returns both the count of newly inserted (non-duplicate) messages and the subset
    /// of those messages kept in storage after `maxMessagesPerArea` pruning.
    @discardableResult
    public func addMessagesDetailed(_ newMessages: [StoredMessage], maxMessagesPerArea: Int = SettingsHelper.DEFAULT_MAX_MESSAGES) -> MessageInsertResult {
        guard !newMessages.isEmpty else {
            return MessageInsertResult(insertedCount: 0, keptMessages: [])
        }

        var insertedTotal = 0
        var keptMessages = [StoredMessage]()
        var movedDuplicatesCount = 0
        var singleChangedArea: String?
        accessQueue.sync {
            var areas = loadAreasLocked()
            let grouped = Dictionary(grouping: newMessages, by: { $0.areaTag.uppercased() })
            if grouped.count == 1 {
                singleChangedArea = grouped.keys.first
            }

            var movedDuplicates = [StoredMessage]()

            for (areaTag, incoming) in grouped {
                var existing = loadMessagesLocked(forArea: areaTag)
                let isDuplicatesArea = (areaTag == MailStorage.duplicateEchomailTag)
                let isEchoArea = (areaTag != MailStorage.netmailTag
                    && areaTag != MailStorage.sentNetmailTag
                    && !isDuplicatesArea)

                var addedInArea = [StoredMessage]()
                if isDuplicatesArea {
                    var seenIds = Set(existing.map { $0.id })
                    for msg in incoming {
                        if !seenIds.contains(msg.id) {
                            seenIds.insert(msg.id)
                            existing.append(msg)
                            addedInArea.append(msg)
                        }
                    }
                } else {
                    var seenKeys = Set(existing.map { $0.dedupKey })
                    for msg in incoming {
                        let key = msg.dedupKey
                        if !seenKeys.contains(key) {
                            seenKeys.insert(key)
                            existing.append(msg)
                            addedInArea.append(msg)
                        } else if isEchoArea {
                            let duplicateCopy = StoredMessage(
                                id: UUID().uuidString,
                                areaTag: MailStorage.duplicateEchomailTag,
                                originalAreaTag: msg.originalAreaTag ?? areaTag,
                                fromName: msg.fromName,
                                toName: msg.toName,
                                fromAddress: msg.fromAddress,
                                toAddress: msg.toAddress,
                                subject: msg.subject,
                                date: msg.date,
                                dateString: msg.dateString,
                                receivedDate: msg.receivedDate,
                                body: msg.body,
                                kludges: msg.kludges,
                                msgId: msg.msgId,
                                replyId: msg.replyId,
                                isRead: false,
                                isOutbound: msg.isOutbound,
                                isSent: msg.isSent,
                                attributesRaw: msg.attributesRaw
                            )
                            movedDuplicates.append(duplicateCopy)
                        }
                    }
                }

                if !addedInArea.isEmpty {
                    let addedCount = addedInArea.count
                    existing = sortMessagesNewestFirst(existing)
                    if maxMessagesPerArea > 0 && existing.count > maxMessagesPerArea {
                        existing = Array(existing.prefix(maxMessagesPerArea))
                        let keptIds = Set(existing.map { $0.id })
                        addedInArea = addedInArea.filter { keptIds.contains($0.id) }
                    }
                    cachedMessagesByArea[areaTag] = existing
                    deletedAreas.remove(areaTag)
                    dirtyAreas.insert(areaTag)
                    insertedTotal += addedCount
                    keptMessages.append(contentsOf: addedInArea)
                }

                updateAreaMetadata(&areas, tag: areaTag, messages: existing)
            }

            if !movedDuplicates.isEmpty {
                var duplicates = loadMessagesLocked(forArea: MailStorage.duplicateEchomailTag)
                duplicates.append(contentsOf: movedDuplicates)
                duplicates = sortMessagesNewestFirst(duplicates)
                if maxMessagesPerArea > 0 && duplicates.count > maxMessagesPerArea {
                    duplicates = Array(duplicates.prefix(maxMessagesPerArea))
                }
                cachedMessagesByArea[MailStorage.duplicateEchomailTag] = duplicates
                deletedAreas.remove(MailStorage.duplicateEchomailTag)
                dirtyAreas.insert(MailStorage.duplicateEchomailTag)
                updateAreaMetadata(&areas, tag: MailStorage.duplicateEchomailTag, messages: duplicates)
                movedDuplicatesCount = movedDuplicates.count
            }

            cachedAreas = sortAreas(areas)
            areasMetadataDirty = true
        }

        flushPendingWrites()

        if insertedTotal > 0 || movedDuplicatesCount > 0 {
            if insertedTotal == 0 && movedDuplicatesCount > 0 {
                postUpdateNotification(areaTag: MailStorage.duplicateEchomailTag)
            } else if movedDuplicatesCount > 0 {
                postUpdateNotification(areaTag: nil)
            } else {
                postUpdateNotification(areaTag: singleChangedArea)
            }
        }
        return MessageInsertResult(insertedCount: insertedTotal, keptMessages: keptMessages)
    }

    public func markMessageRead(id: String, inArea tag: String) {
        let normalized = tag.uppercased()
        var changed = false
        accessQueue.sync {
            var messages = loadMessagesLocked(forArea: normalized)
            if let idx = messages.firstIndex(where: { $0.id == id }), !messages[idx].isRead {
                messages[idx].isRead = true
                cachedMessagesByArea[normalized] = messages
                dirtyAreas.insert(normalized)
                var areas = loadAreasLocked()
                updateAreaMetadata(&areas, tag: normalized, messages: messages)
                cachedAreas = sortAreas(areas)
                areasMetadataDirty = true
                changed = true
            }
        }
        if changed {
            scheduleAsyncPersistence()
            postUpdateNotification(areaTag: normalized)
        }
    }

    public func markAllRead(inArea tag: String) {
        let normalized = tag.uppercased()
        var changed = false
        accessQueue.sync {
            var messages = loadMessagesLocked(forArea: normalized)
            for idx in messages.indices where !messages[idx].isRead {
                messages[idx].isRead = true
                changed = true
            }
            if changed {
                cachedMessagesByArea[normalized] = messages
                dirtyAreas.insert(normalized)
                var areas = loadAreasLocked()
                updateAreaMetadata(&areas, tag: normalized, messages: messages)
                cachedAreas = sortAreas(areas)
                areasMetadataDirty = true
            }
        }
        if changed {
            scheduleAsyncPersistence()
            postUpdateNotification(areaTag: normalized)
        }
    }

    public func markOutboundMessagesSent() {
        var anyModified = false
        accessQueue.sync {
            let areas = loadAreasLocked()
            for area in areas {
                var messages = loadMessagesLocked(forArea: area.tag)
                var modified = false
                for idx in messages.indices where messages[idx].isOutbound && !messages[idx].isSent {
                    messages[idx].isSent = true
                    modified = true
                }
                if modified {
                    cachedMessagesByArea[area.tag] = messages
                    dirtyAreas.insert(area.tag)
                    anyModified = true
                }
            }
        }
        if anyModified {
            flushPendingWrites()
            postUpdateNotification()
        }
    }

    public func deleteMessage(id: String, inArea tag: String) {
        let normalized = tag.uppercased()
        var removed = false
        accessQueue.sync {
            var messages = loadMessagesLocked(forArea: normalized)
            let beforeCount = messages.count
            messages.removeAll { $0.id == id }
            if messages.count != beforeCount {
                cachedMessagesByArea[normalized] = messages
                dirtyAreas.insert(normalized)
                var areas = loadAreasLocked()
                updateAreaMetadata(&areas, tag: normalized, messages: messages)
                cachedAreas = sortAreas(areas)
                areasMetadataDirty = true
                removed = true
            }
        }
        if removed {
            scheduleAsyncPersistence()
            postUpdateNotification(areaTag: normalized)
        }
    }

    /// Removes all messages in the specified folder/area while keeping the folder itself intact.
    /// Returns the number of deleted messages.
    @discardableResult
    public func deleteAllMessages(inArea tag: String) -> Int {
        let normalized = tag.uppercased()
        var removedCount = 0
        accessQueue.sync {
            let messages = loadMessagesLocked(forArea: normalized)
            removedCount = messages.count
            if removedCount > 0 {
                cachedMessagesByArea[normalized] = []
                dirtyAreas.insert(normalized)
                var areas = loadAreasLocked()
                updateAreaMetadata(&areas, tag: normalized, messages: [])
                cachedAreas = sortAreas(areas)
                areasMetadataDirty = true
            }
        }
        if removedCount > 0 {
            scheduleAsyncPersistence()
            postUpdateNotification(areaTag: normalized)
        }
        return removedCount
    }

    public func deleteArea(tag: String) {
        let normalized = tag.uppercased()
        guard normalized != MailStorage.netmailTag
            && normalized != MailStorage.sentNetmailTag
            && normalized != MailStorage.duplicateEchomailTag else { return }
        accessQueue.sync {
            var areas = loadAreasLocked()
            areas.removeAll { $0.tag == normalized }
            cachedAreas = sortAreas(areas)
            cachedMessagesByArea.removeValue(forKey: normalized)
            dirtyAreas.remove(normalized)
            deletedAreas.insert(normalized)
            areasMetadataDirty = true
        }
        scheduleAsyncPersistence()
        postUpdateNotification(areaTag: normalized)
    }

    // MARK: - Retention Cleanup (30-Day Age-Based Pruning)

    /// Returns `true` when a message is eligible to be removed by retention cleanup:
    /// read, not waiting in the outbound queue, and written before `cutoffDate`.
    public static func isMessageEligibleForCleanup(_ message: StoredMessage, cutoffDate: Date) -> Bool {
        guard message.isRead else {
            return false
        }
        if message.isOutbound && !message.isSent {
            return false
        }
        return message.date < cutoffDate
    }

    /// Counts how many messages in `scope` would be deleted without modifying storage.
    public func previewCleanup(
        scope: MailCleanupScope,
        olderThanDays: Int = SettingsHelper.DEFAULT_MAIL_RETENTION_DAYS,
        referenceDate: Date = Date()
    ) -> MailCleanupResult {
        return performCleanup(scope: scope, olderThanDays: olderThanDays, referenceDate: referenceDate, dryRun: true)
    }

    /// Asynchronously counts how many messages in `scope` would be deleted without blocking the calling thread.
    public func previewCleanupAsync(
        scope: MailCleanupScope,
        olderThanDays: Int = SettingsHelper.DEFAULT_MAIL_RETENTION_DAYS,
        referenceDate: Date = Date(),
        completion: @escaping (MailCleanupResult) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let result = self.previewCleanup(scope: scope, olderThanDays: olderThanDays, referenceDate: referenceDate)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    /// Removes read, sent/inbound messages older than `olderThanDays` within `scope`,
    /// keeping unread messages, unsent outbound messages, and area subscriptions intact.
    @discardableResult
    public func cleanupMessages(
        scope: MailCleanupScope,
        olderThanDays: Int = SettingsHelper.DEFAULT_MAIL_RETENTION_DAYS,
        referenceDate: Date = Date()
    ) -> MailCleanupResult {
        return performCleanup(scope: scope, olderThanDays: olderThanDays, referenceDate: referenceDate, dryRun: false)
    }

    private func performCleanup(
        scope: MailCleanupScope,
        olderThanDays: Int,
        referenceDate: Date,
        dryRun: Bool
    ) -> MailCleanupResult {
        guard !scope.isEmpty else {
            return MailCleanupResult()
        }
        let clampedDays = max(1, olderThanDays)
        let cutoffDate = referenceDate.addingTimeInterval(-TimeInterval(clampedDays) * 24.0 * 60.0 * 60.0)

        var echomailAreasRemoved = 0
        var duplicatesRemoved = 0
        var inboxNetmailRemoved = 0
        var sentNetmailRemoved = 0
        var modifiedAreaTags: [String] = []

        accessQueue.sync {
            var areas = loadAreasLocked()
            for area in areas {
                let matchesScope = area.isNetmailFolder ? scope.contains(.netmail) : scope.contains(.echomail)
                guard matchesScope, area.totalCount > 0 else { continue }

                let existing = loadMessagesLocked(forArea: area.tag)
                guard !existing.isEmpty else { continue }

                var kept: [StoredMessage] = []
                kept.reserveCapacity(existing.count)
                var removedInArea = 0

                for msg in existing {
                    if MailStorage.isMessageEligibleForCleanup(msg, cutoffDate: cutoffDate) {
                        removedInArea += 1
                    } else {
                        kept.append(msg)
                    }
                }

                guard removedInArea > 0 else { continue }

                if area.isNetmail {
                    inboxNetmailRemoved += removedInArea
                } else if area.isSentNetmail {
                    sentNetmailRemoved += removedInArea
                } else if area.isDuplicates {
                    duplicatesRemoved += removedInArea
                } else {
                    echomailAreasRemoved += removedInArea
                }

                if !dryRun {
                    cachedMessagesByArea[area.tag] = kept
                    dirtyAreas.insert(area.tag)
                    updateAreaMetadata(&areas, tag: area.tag, messages: kept)
                    modifiedAreaTags.append(area.tag)
                }
            }

            if !dryRun && !modifiedAreaTags.isEmpty {
                cachedAreas = sortAreas(areas)
                areasMetadataDirty = true
            }
        }

        if !dryRun && !modifiedAreaTags.isEmpty {
            flushPendingWrites()
            let singleAreaTag = modifiedAreaTags.count == 1 ? modifiedAreaTags.first : nil
            postUpdateNotification(areaTag: singleAreaTag)
        }

        return MailCleanupResult(
            echomailAreasRemoved: echomailAreasRemoved,
            duplicatesRemoved: duplicatesRemoved,
            inboxNetmailRemoved: inboxNetmailRemoved,
            sentNetmailRemoved: sentNetmailRemoved
        )
    }

    // MARK: - Persistence Helpers

    private var areasFileURL: URL {
        return msgbaseDirectory.appendingPathComponent("areas.json")
    }

    private func messagesFileURL(forArea tag: String) -> URL {
        let upper = tag.uppercased()
        if let cached = areaURLCache[upper] {
            return cached
        }
        let hash = FidoCrypto.encodeHex(FidoCrypto.md5(Data(upper.utf8)))
        let url = msgbaseDirectory.appendingPathComponent("area_\(hash).json")
        areaURLCache[upper] = url
        return url
    }

    private func loadAreasLocked() -> [MessageArea] {
        if let cached = cachedAreas {
            return cached
        }
        guard let data = try? Data(contentsOf: areasFileURL),
              let areas = try? decoder.decode([MessageArea].self, from: data) else {
            let defaults = sortAreas([
                MessageArea(tag: MailStorage.netmailTag),
                MessageArea(tag: MailStorage.sentNetmailTag),
                MessageArea(tag: MailStorage.duplicateEchomailTag)
            ])
            cachedAreas = defaults
            return defaults
        }
        let sorted = sortAreas(areas)
        cachedAreas = sorted
        return sorted
    }

    private func loadMessagesLocked(forArea tag: String) -> [StoredMessage] {
        let upper = tag.uppercased()
        if let cached = cachedMessagesByArea[upper] {
            return cached
        }
        if deletedAreas.contains(upper) {
            return []
        }
        let url = messagesFileURL(forArea: upper)
        guard let data = try? Data(contentsOf: url),
              let messages = try? decoder.decode([StoredMessage].self, from: data) else {
            cachedMessagesByArea[upper] = []
            return []
        }

        var anyNormalized = false
        let normalizedMessages = messages.map { msg -> StoredMessage in
            guard !msg.isOutbound,
                  let tz = FidoPacket.parseTZUTC(fromKludges: msg.kludges),
                  let correctedDate = FidoPacket.parseFTS1Date(msg.dateString, timeZone: tz),
                  abs(correctedDate.timeIntervalSince(msg.date)) >= 60.0 else {
                return msg
            }
            anyNormalized = true
            return StoredMessage(
                id: msg.id,
                areaTag: msg.areaTag,
                originalAreaTag: msg.originalAreaTag,
                fromName: msg.fromName,
                toName: msg.toName,
                fromAddress: msg.fromAddress,
                toAddress: msg.toAddress,
                subject: msg.subject,
                date: correctedDate,
                dateString: msg.dateString,
                receivedDate: msg.receivedDate,
                body: msg.body,
                kludges: msg.kludges,
                msgId: msg.msgId,
                replyId: msg.replyId,
                isRead: msg.isRead,
                isOutbound: msg.isOutbound,
                isSent: msg.isSent,
                attributesRaw: msg.attributesRaw
            )
        }

        let sorted = sortMessagesNewestFirst(normalizedMessages)
        let orderChanged = sorted.count == messages.count && zip(sorted, messages).contains { $0.id != $1.id }
        cachedMessagesByArea[upper] = sorted
        if anyNormalized || orderChanged {
            dirtyAreas.insert(upper)
            if var areas = cachedAreas {
                updateAreaMetadata(&areas, tag: upper, messages: sorted)
                cachedAreas = sortAreas(areas)
                areasMetadataDirty = true
            }
            scheduleAsyncPersistence()
        }
        return sorted
    }

    private func sortMessagesNewestFirst(_ messages: [StoredMessage]) -> [StoredMessage] {
        return messages.sorted { lhs, rhs in
            let lhsReceived = lhs.effectiveReceivedDate
            let rhsReceived = rhs.effectiveReceivedDate
            if lhsReceived != rhsReceived {
                return lhsReceived > rhsReceived
            }
            if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            return false
        }
    }

    private func scheduleAsyncPersistence() {
        persistenceQueue.async { [weak self] in
            self?.flushDirtyStateOnPersistenceQueue()
        }
    }

    private func flushDirtyStateOnPersistenceQueue() {
        var areasToSave: [MessageArea]?
        var messageSnapshots: [(url: URL, messages: [StoredMessage])] = []
        var urlsToDelete: [URL] = []

        accessQueue.sync {
            if areasMetadataDirty, let areas = cachedAreas {
                areasToSave = areas
                areasMetadataDirty = false
            }
            if !dirtyAreas.isEmpty {
                for tag in dirtyAreas {
                    if let msgs = cachedMessagesByArea[tag] {
                        messageSnapshots.append((messagesFileURL(forArea: tag), msgs))
                    }
                }
                dirtyAreas.removeAll()
            }
            if !deletedAreas.isEmpty {
                for tag in deletedAreas {
                    urlsToDelete.append(messagesFileURL(forArea: tag))
                }
                deletedAreas.removeAll()
            }
        }

        for snapshot in messageSnapshots {
            if let data = try? encoder.encode(snapshot.messages) {
                try? data.write(to: snapshot.url, options: .atomic)
            }
        }
        for url in urlsToDelete {
            try? fileManager.removeItem(at: url)
        }
        if let areas = areasToSave {
            if let data = try? encoder.encode(areas) {
                try? data.write(to: areasFileURL, options: .atomic)
            }
        }
    }

    private func updateAreaMetadata(_ areas: inout [MessageArea], tag: String, messages: [StoredMessage]) {
        var unread = 0
        var lastDate: Date?
        for msg in messages {
            if !msg.isRead {
                unread += 1
            }
            let sortDate = msg.effectiveReceivedDate
            if let currentLast = lastDate {
                if sortDate > currentLast {
                    lastDate = sortDate
                }
            } else {
                lastDate = sortDate
            }
        }
        if let idx = areas.firstIndex(where: { $0.tag == tag }) {
            areas[idx].totalCount = messages.count
            areas[idx].unreadCount = unread
            areas[idx].lastMessageDate = lastDate
        } else {
            areas.append(MessageArea(tag: tag, totalCount: messages.count, unreadCount: unread, lastMessageDate: lastDate))
        }
    }

    private func sortAreas(_ areas: [MessageArea]) -> [MessageArea] {
        return areas.sorted { lhs, rhs in
            if lhs.isNetmail != rhs.isNetmail {
                return lhs.isNetmail
            }
            if lhs.isSentNetmail != rhs.isSentNetmail {
                return lhs.isSentNetmail
            }
            if lhs.isDuplicates != rhs.isDuplicates {
                return !lhs.isDuplicates
            }
            return lhs.tag < rhs.tag
        }
    }

    private func postUpdateNotification(areaTag: String? = nil) {
        let userInfo: [AnyHashable: Any]? = areaTag.map { [MailStorage.updatedAreaTagUserInfoKey: $0] }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: MailStorage.didUpdateNotification, object: nil, userInfo: userInfo)
        }
    }
}
