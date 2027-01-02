//
//  MailNotificationManager.swift
//  Aftershock
//
//  Manages local iOS notifications and app icon badge counts whenever new FidoNet
//  Netmail or Echomail addressed to the user arrives during polling or packet tossing.
//

import Foundation
import UIKit
import UserNotifications

public struct MailNotificationPayload: Equatable {
    public let identifier: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let threadIdentifier: String
    public let userInfo: [String: String]
    public let badgeCount: Int?

    public init(
        identifier: String,
        title: String,
        subtitle: String,
        body: String,
        threadIdentifier: String,
        userInfo: [String: String],
        badgeCount: Int?
    ) {
        self.identifier = identifier
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.threadIdentifier = threadIdentifier
        self.userInfo = userInfo
        self.badgeCount = badgeCount
    }
}

public enum MailNotificationTarget: Equatable {
    case netmail(messageId: String?)
    case echomail(areaTag: String?, messageId: String?)

    public init?(userInfo: [AnyHashable: Any]) {
        guard let kind = userInfo[MailNotificationManager.UserInfoKey.kind] as? String else {
            return nil
        }
        let areaTag = userInfo[MailNotificationManager.UserInfoKey.areaTag] as? String
        let messageId = userInfo[MailNotificationManager.UserInfoKey.messageId] as? String

        switch kind {
        case MailNotificationManager.NotificationKind.netmail:
            self = .netmail(messageId: messageId)
        case MailNotificationManager.NotificationKind.echomail:
            self = .echomail(areaTag: areaTag, messageId: messageId)
        default:
            return nil
        }
    }
}

public struct MailNotificationPreferences: Equatable {
    public let notifyNetmail: Bool
    public let notifyEchomailMode: String
    public let sysopName: String

    public var isAnyNotificationEnabled: Bool {
        return notifyNetmail || notifyEchomailMode != "off"
    }

    public init(notifyNetmail: Bool, notifyEchomailMode: String, sysopName: String) {
        self.notifyNetmail = notifyNetmail
        self.notifyEchomailMode = SettingsHelper.normalizedNotifyEchomailMode(notifyEchomailMode)
        self.sysopName = sysopName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func resolve(
        settings: InstanceSettings? = GlobalSettings.instance.settings,
        defaults: UserDefaults = .standard
    ) -> MailNotificationPreferences {
        let notifyNetmail = settings?.notifyNetmailEnabled ?? SettingsHelper.readBoolValue(
            from: defaults,
            forKey: SettingsHelper.Keys.notifyNetmailEnabled,
            defaultValue: SettingsHelper.DEFAULT_NOTIFY_NETMAIL_ENABLED
        )
        let rawMode = settings?.notifyEchomailMode
            ?? defaults.string(forKey: SettingsHelper.Keys.notifyEchomailMode)
            ?? SettingsHelper.DEFAULT_NOTIFY_ECHOMAIL_MODE
        let sysopName = settings?.sysopName
            ?? defaults.string(forKey: SettingsHelper.Keys.sysopName)
            ?? ""
        return MailNotificationPreferences(
            notifyNetmail: notifyNetmail,
            notifyEchomailMode: rawMode,
            sysopName: sysopName
        )
    }
}

public final class MailNotificationManager: NSObject, UNUserNotificationCenterDelegate {

    public static let shared = MailNotificationManager()
    public static let authorizationStatusDidChangeNotification = Notification.Name("AftershockNotificationAuthorizationDidChange")

    public enum UserInfoKey {
        public static let kind = "kind"
        public static let areaTag = "areaTag"
        public static let messageId = "messageId"
    }

    public enum NotificationKind {
        public static let netmail = "netmail"
        public static let echomail = "echomail"
    }

    private let stateLock = NSLock()
    private let badgeUpdateQueue = DispatchQueue(label: "com.asvcorp.Aftershock.BadgeUpdate", qos: .utility)
    private var isConfigured = false
    private var onNotificationTapped: ((MailNotificationTarget) -> Void)?
    private var pendingTarget: MailNotificationTarget?
    private var _authorizationStatus: UNAuthorizationStatus = .notDetermined

    public var authorizationStatus: UNAuthorizationStatus {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _authorizationStatus
    }

    private override init() {
        super.init()
    }

    // MARK: - Lifecycle & Configuration

    /// Configures `UNUserNotificationCenter.current().delegate`, observes storage/settings changes
    /// to keep the app icon badge synchronized, and requests notification permission if needed.
    public func configure(onNotificationTapped: @escaping (MailNotificationTarget) -> Void) {
        let shouldObserve: Bool
        let targetToDeliver: MailNotificationTarget?

        stateLock.lock()
        self.onNotificationTapped = onNotificationTapped
        shouldObserve = !isConfigured
        isConfigured = true
        targetToDeliver = pendingTarget
        pendingTarget = nil
        stateLock.unlock()

        UNUserNotificationCenter.current().delegate = self

        if shouldObserve {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleStorageOrSettingsChanged),
                name: MailStorage.didUpdateNotification,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleStorageOrSettingsChanged),
                name: GlobalSettings.settingsChangedNotification,
                object: nil
            )
        }

        refreshAuthorizationStatus { [weak self] status in
            guard let self = self else { return }
            let prefs = MailNotificationPreferences.resolve()
            let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            if prefs.isAnyNotificationEnabled && status == .notDetermined && !isRunningTests {
                self.requestAuthorizationIfNeeded()
            } else {
                self.updateApplicationBadge()
            }
        }

        if let target = targetToDeliver {
            DispatchQueue.main.async {
                onNotificationTapped(target)
            }
        }
    }

    /// Queries iOS for the current notification authorization status and updates the cached value.
    public func refreshAuthorizationStatus(completion: ((UNAuthorizationStatus) -> Void)? = nil) {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            self?.setAuthorizationStatus(status)
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: MailNotificationManager.authorizationStatusDidChangeNotification,
                    object: nil
                )
                completion?(status)
            }
        }
    }

    /// Requests alert, sound, and badge notification authorization if the user has not been prompted yet.
    public func requestAuthorizationIfNeeded(completion: ((Bool) -> Void)? = nil) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            self?.setAuthorizationStatus(status)

            switch status {
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                    if let error = error {
                        Logger.instance.log(message: String(
                            format: NSLocalizedString("Notifications: authorization error (%@)", comment: ""),
                            error.localizedDescription
                        ))
                    }
                    self?.refreshAuthorizationStatus { _ in
                        self?.updateApplicationBadge()
                        completion?(granted)
                    }
                }
            case .authorized, .provisional:
                DispatchQueue.main.async {
                    completion?(true)
                }
            case .denied:
                DispatchQueue.main.async {
                    completion?(false)
                }
            @unknown default:
                DispatchQueue.main.async {
                    completion?(true)
                }
            }
        }
    }

    // MARK: - Recipient Matching & Filtering

    /// Normalizes a FidoNet user/recipient name for case-, diacritic-, underscore-,
    /// whitespace-, and parenthesized-number-insensitive comparison.
    public static func normalizedRecipientName(_ raw: String) -> String {
        let stripped = PacketProcessor.stripParenthesizedNumbers(from: raw)
        let underscoresReplaced = stripped.replacingOccurrences(of: "_", with: " ")
        let components = underscoresReplaced.split(whereSeparator: { $0.isWhitespace })
        return components.joined(separator: " ")
    }

    /// Returns `true` when `message.toName` matches the configured `sysopName`.
    public static func isMessageAddressedToUser(_ message: StoredMessage, sysopName: String) -> Bool {
        let normalizedSysop = normalizedRecipientName(sysopName)
        guard !normalizedSysop.isEmpty else { return false }

        let normalizedTo = normalizedRecipientName(message.toName)
        guard !normalizedTo.isEmpty else { return false }

        return normalizedTo.compare(
            normalizedSysop,
            options: [.caseInsensitive, .diacriticInsensitive]
        ) == .orderedSame
    }

    /// Filters newly tossed messages into inbound Netmail and Echomail messages that should
    /// trigger notifications according to `preferences`.
    public static func filterNotifiableMessages(
        _ messages: [StoredMessage],
        preferences: MailNotificationPreferences
    ) -> (netmail: [StoredMessage], echomail: [StoredMessage]) {
        guard !messages.isEmpty, preferences.isAnyNotificationEnabled else {
            return ([], [])
        }

        var netmail = [StoredMessage]()
        var echomail = [StoredMessage]()

        for msg in messages {
            guard !msg.isOutbound && !msg.isRead else { continue }
            let area = msg.areaTag.uppercased()
            if area == MailStorage.sentNetmailTag || area == MailStorage.duplicateEchomailTag {
                continue
            }

            if area == MailStorage.netmailTag {
                if preferences.notifyNetmail {
                    netmail.append(msg)
                }
            } else {
                switch preferences.notifyEchomailMode {
                case "all":
                    echomail.append(msg)
                case "personal":
                    if isMessageAddressedToUser(msg, sysopName: preferences.sysopName) {
                        echomail.append(msg)
                    }
                default:
                    break
                }
            }
        }

        return (netmail, echomail)
    }

    // MARK: - Payload Generation

    /// Builds local notification payloads for newly arrived Netmail and/or Echomail messages.
    public static func buildPayloads(
        netmail: [StoredMessage],
        echomail: [StoredMessage],
        badgeCount: Int?
    ) -> [MailNotificationPayload] {
        var payloads = [MailNotificationPayload]()

        if !netmail.isEmpty {
            let sorted = netmail.sorted { lhs, rhs in
                if lhs.effectiveReceivedDate != rhs.effectiveReceivedDate {
                    return lhs.effectiveReceivedDate > rhs.effectiveReceivedDate
                }
                return lhs.date > rhs.date
            }
            let latest = sorted[0]
            let senderSubtitle = formatSender(latest)

            if sorted.count == 1 {
                payloads.append(MailNotificationPayload(
                    identifier: "aftershock.netmail.\(latest.id)",
                    title: NSLocalizedString("New Netmail", comment: ""),
                    subtitle: senderSubtitle,
                    body: latest.subject,
                    threadIdentifier: "aftershock.netmail",
                    userInfo: [
                        UserInfoKey.kind: NotificationKind.netmail,
                        UserInfoKey.areaTag: MailStorage.netmailTag,
                        UserInfoKey.messageId: latest.id
                    ],
                    badgeCount: badgeCount
                ))
            } else {
                let title = String(
                    format: NSLocalizedString("%d New Netmails", comment: ""),
                    sorted.count
                )
                let body = String(
                    format: NSLocalizedString("Latest: %@ — and %d more", comment: ""),
                    latest.subject,
                    sorted.count - 1
                )
                payloads.append(MailNotificationPayload(
                    identifier: "aftershock.netmail.batch.\(UUID().uuidString)",
                    title: title,
                    subtitle: senderSubtitle,
                    body: body,
                    threadIdentifier: "aftershock.netmail",
                    userInfo: [
                        UserInfoKey.kind: NotificationKind.netmail,
                        UserInfoKey.areaTag: MailStorage.netmailTag
                    ],
                    badgeCount: badgeCount
                ))
            }
        }

        if !echomail.isEmpty {
            let sorted = echomail.sorted { lhs, rhs in
                if lhs.effectiveReceivedDate != rhs.effectiveReceivedDate {
                    return lhs.effectiveReceivedDate > rhs.effectiveReceivedDate
                }
                return lhs.date > rhs.date
            }
            let latest = sorted[0]
            let uniqueAreas = Array(Set(sorted.map { $0.areaTag.uppercased() })).sorted()

            if sorted.count == 1 {
                let areaTag = latest.areaTag.uppercased()
                let title = String(
                    format: NSLocalizedString("New Echomail in %@", comment: ""),
                    areaTag
                )
                payloads.append(MailNotificationPayload(
                    identifier: "aftershock.echomail.\(latest.id)",
                    title: title,
                    subtitle: formatSender(latest),
                    body: latest.subject,
                    threadIdentifier: "aftershock.echo.\(areaTag)",
                    userInfo: [
                        UserInfoKey.kind: NotificationKind.echomail,
                        UserInfoKey.areaTag: areaTag,
                        UserInfoKey.messageId: latest.id
                    ],
                    badgeCount: badgeCount
                ))
            } else if uniqueAreas.count == 1 {
                let areaTag = uniqueAreas[0]
                let title = String(
                    format: NSLocalizedString("%d New Echomails in %@", comment: ""),
                    sorted.count,
                    areaTag
                )
                let body = String(
                    format: NSLocalizedString("Latest: %@ — and %d more", comment: ""),
                    latest.subject,
                    sorted.count - 1
                )
                payloads.append(MailNotificationPayload(
                    identifier: "aftershock.echomail.batch.\(areaTag).\(UUID().uuidString)",
                    title: title,
                    subtitle: latest.fromName,
                    body: body,
                    threadIdentifier: "aftershock.echo.\(areaTag)",
                    userInfo: [
                        UserInfoKey.kind: NotificationKind.echomail,
                        UserInfoKey.areaTag: areaTag
                    ],
                    badgeCount: badgeCount
                ))
            } else {
                let title = String(
                    format: NSLocalizedString("%d New Echomails", comment: ""),
                    sorted.count
                )
                let previewAreas = uniqueAreas.prefix(3).joined(separator: ", ")
                let subtitle = uniqueAreas.count > 3 ? "\(previewAreas)…" : previewAreas
                let body = String(
                    format: NSLocalizedString("%@: %@", comment: ""),
                    latest.fromName,
                    latest.subject
                )
                payloads.append(MailNotificationPayload(
                    identifier: "aftershock.echomail.multi.\(UUID().uuidString)",
                    title: title,
                    subtitle: subtitle,
                    body: body,
                    threadIdentifier: "aftershock.echomail",
                    userInfo: [
                        UserInfoKey.kind: NotificationKind.echomail
                    ],
                    badgeCount: badgeCount
                ))
            }
        }

        return payloads
    }

    private static func formatSender(_ message: StoredMessage) -> String {
        let name = message.fromName.trimmingCharacters(in: .whitespacesAndNewlines)
        let addr = message.fromAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !addr.isEmpty && addr != "0:0/0.0" && addr != "0:0/0" {
            return "\(name) (\(addr))"
        }
        return name
    }

    // MARK: - Badge Calculation

    /// Computes the unread count that matches the user's notification preferences.
    public static func computeBadgeCount(
        storage: MailStorage,
        preferences: MailNotificationPreferences
    ) -> Int {
        guard preferences.isAnyNotificationEnabled else {
            return 0
        }

        var badge = 0
        if preferences.notifyNetmail {
            badge += storage.totalUnreadCounts().netmail
        }

        switch preferences.notifyEchomailMode {
        case "all":
            badge += storage.totalUnreadCounts().echoes
        case "personal":
            if !preferences.sysopName.isEmpty {
                badge += storage.unreadEchoMessageCount { msg in
                    isMessageAddressedToUser(msg, sysopName: preferences.sysopName)
                }
            }
        default:
            break
        }

        return max(0, badge)
    }

    /// Synchronizes the iOS app icon badge with current unread notifiable messages.
    public func updateApplicationBadge(
        storage: MailStorage = .shared,
        settings: InstanceSettings? = GlobalSettings.instance.settings
    ) {
        let prefs = MailNotificationPreferences.resolve(settings: settings)
        let count = MailNotificationManager.computeBadgeCount(storage: storage, preferences: prefs)
        applyBadgeCount(count)
    }

    private func applyBadgeCount(_ count: Int) {
        if #available(iOS 16.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(count, withCompletionHandler: nil)
        } else {
            DispatchQueue.main.async {
                UIApplication.shared.applicationIconBadgeNumber = count
            }
        }
    }

    // MARK: - Notification Delivery

    /// Evaluates newly tossed messages and schedules local notifications for any Netmail or
    /// Echomail matching the user's preferences.
    public func notifyNewMessages(
        _ messages: [StoredMessage],
        settings: InstanceSettings? = GlobalSettings.instance.settings,
        storage: MailStorage = .shared,
        completion: (() -> Void)? = nil
    ) {
        let prefs = MailNotificationPreferences.resolve(settings: settings)
        let filtered = MailNotificationManager.filterNotifiableMessages(messages, preferences: prefs)
        let badgeCount = MailNotificationManager.computeBadgeCount(storage: storage, preferences: prefs)

        guard !filtered.netmail.isEmpty || !filtered.echomail.isEmpty else {
            applyBadgeCount(badgeCount)
            completion?()
            return
        }

        let payloads = MailNotificationManager.buildPayloads(
            netmail: filtered.netmail,
            echomail: filtered.echomail,
            badgeCount: badgeCount
        )

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] notificationSettings in
            let status = notificationSettings.authorizationStatus
            self?.setAuthorizationStatus(status)

            let canDeliver: Bool
            switch status {
            case .authorized, .provisional:
                canDeliver = true
            case .denied, .notDetermined:
                canDeliver = false
            @unknown default:
                canDeliver = true
            }

            guard canDeliver else {
                self?.applyBadgeCount(badgeCount)
                if status == .denied {
                    Logger.instance.log(message: NSLocalizedString("Notifications: skipped alert (disabled in iOS Settings)", comment: ""))
                }
                completion?()
                return
            }

            let group = DispatchGroup()
            for payload in payloads {
                let content = UNMutableNotificationContent()
                content.title = payload.title
                content.subtitle = payload.subtitle
                content.body = payload.body
                content.sound = .default
                content.threadIdentifier = payload.threadIdentifier
                content.userInfo = payload.userInfo
                if let badge = payload.badgeCount {
                    content.badge = NSNumber(value: badge)
                }

                let request = UNNotificationRequest(
                    identifier: payload.identifier,
                    content: content,
                    trigger: nil
                )
                group.enter()
                center.add(request) { error in
                    if let error = error {
                        Logger.instance.log(message: String(
                            format: NSLocalizedString("Notifications: failed to schedule alert (%@)", comment: ""),
                            error.localizedDescription
                        ))
                    }
                    group.leave()
                }
            }

            group.notify(queue: DispatchQueue.global(qos: .utility)) {
                self?.applyBadgeCount(badgeCount)
                var parts: [String] = []
                if !filtered.netmail.isEmpty {
                    parts.append(String(format: NSLocalizedString("%d Netmail", comment: ""), filtered.netmail.count))
                }
                if !filtered.echomail.isEmpty {
                    parts.append(String(format: NSLocalizedString("%d Echomail", comment: ""), filtered.echomail.count))
                }
                if !parts.isEmpty {
                    Logger.instance.log(message: String(
                        format: NSLocalizedString("Notifications: delivered alert for %@", comment: ""),
                        parts.joined(separator: ", ")
                    ))
                }
                completion?()
            }
        }
    }

    /// Schedules notifications for newly tossed messages and briefly waits (when called off the
    /// main thread, such as during background polling) so iOS accepts the notification requests
    /// before a `BGAppRefreshTask` completes.
    public func notifyNewMessagesAndWait(
        _ messages: [StoredMessage],
        settings: InstanceSettings? = GlobalSettings.instance.settings,
        storage: MailStorage = .shared,
        timeout: TimeInterval = 2.0
    ) {
        if Thread.isMainThread {
            notifyNewMessages(messages, settings: settings, storage: storage, completion: nil)
            return
        }
        let semaphore = DispatchSemaphore(value: 0)
        notifyNewMessages(messages, settings: settings, storage: storage) {
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
    }

    // MARK: - UNUserNotificationCenterDelegate

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if #available(iOS 14.0, *) {
            completionHandler([.banner, .list, .sound, .badge])
        } else {
            completionHandler([.alert, .sound, .badge])
        }
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let target = MailNotificationTarget(userInfo: userInfo) {
            deliverNavigationTarget(target)
        }
        completionHandler()
    }

    private func deliverNavigationTarget(_ target: MailNotificationTarget) {
        stateLock.lock()
        let handler = onNotificationTapped
        if handler == nil {
            pendingTarget = target
        }
        stateLock.unlock()

        if let handler = handler {
            DispatchQueue.main.async {
                handler(target)
            }
        }
    }

    private func setAuthorizationStatus(_ status: UNAuthorizationStatus) {
        stateLock.lock()
        _authorizationStatus = status
        stateLock.unlock()
    }

    @objc private func handleStorageOrSettingsChanged() {
        badgeUpdateQueue.async { [weak self] in
            self?.updateApplicationBadge()
        }
    }
}
