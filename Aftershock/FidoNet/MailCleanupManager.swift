//
//  MailCleanupManager.swift
//  Aftershock
//
//  Manages manual and monthly automatic retention cleanup for Echomail (including
//  Duplicates) and Netmail (including Sent Netmail), removing read messages older
//  than 30 days while always preserving unread and unsent outbound messages.
//

import Foundation

public final class MailCleanupManager {

    public static let shared = MailCleanupManager()
    public static let didRunCleanupNotification = Notification.Name("AftershockMailCleanupDidRun")

    public static let lastEchomailCleanupKey = "AftershockLastEchomailCleanupDate"
    public static let lastNetmailCleanupKey = "AftershockLastNetmailCleanupDate"

    private let storage: MailStorage
    private let defaults: UserDefaults
    private let calendar: Calendar
    private let logger: (String) -> Void
    private let workQueue = DispatchQueue(label: "com.asvcorp.Aftershock.MailCleanup", qos: .utility)

    public var isMonthlyEchomailEnabled: Bool {
        if defaults === UserDefaults.standard {
            return GlobalSettings.instance.currentMonthlyCleanEchomail
        }
        return SettingsHelper.readBoolValue(
            from: defaults,
            forKey: SettingsHelper.Keys.monthlyCleanEchomail,
            defaultValue: SettingsHelper.DEFAULT_MONTHLY_CLEAN_ECHOMAIL
        )
    }

    public var isMonthlyNetmailEnabled: Bool {
        if defaults === UserDefaults.standard {
            return GlobalSettings.instance.currentMonthlyCleanNetmail
        }
        return SettingsHelper.readBoolValue(
            from: defaults,
            forKey: SettingsHelper.Keys.monthlyCleanNetmail,
            defaultValue: SettingsHelper.DEFAULT_MONTHLY_CLEAN_NETMAIL
        )
    }

    public init(
        storage: MailStorage = .shared,
        defaults: UserDefaults = .standard,
        calendar: Calendar = .current,
        logger: ((String) -> Void)? = nil
    ) {
        self.storage = storage
        self.defaults = defaults
        self.calendar = calendar
        self.logger = logger ?? { message in
            Logger.instance.log(message: message)
        }
    }

    // MARK: - Schedule Helpers

    /// Returns `true` when monthly cleanup is due for the given previous run timestamp.
    public static func isMonthlyCleanupDue(
        lastRun: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        guard let last = lastRun else {
            return true
        }
        guard let nextDueDate = calendar.date(byAdding: .month, value: 1, to: last) else {
            return now.timeIntervalSince(last) >= TimeInterval(SettingsHelper.DEFAULT_MAIL_RETENTION_DAYS) * 24.0 * 60.0 * 60.0
        }
        return now >= nextDueDate
    }

    public func lastCleanupDate(for scope: MailCleanupScope) -> Date? {
        if scope == .echomail {
            return defaults.object(forKey: MailCleanupManager.lastEchomailCleanupKey) as? Date
        }
        if scope == .netmail {
            return defaults.object(forKey: MailCleanupManager.lastNetmailCleanupKey) as? Date
        }
        let echoDate = scope.contains(.echomail)
            ? (defaults.object(forKey: MailCleanupManager.lastEchomailCleanupKey) as? Date)
            : nil
        let netDate = scope.contains(.netmail)
            ? (defaults.object(forKey: MailCleanupManager.lastNetmailCleanupKey) as? Date)
            : nil
        switch (echoDate, netDate) {
        case (let e?, let n?):
            return min(e, n)
        case (let e?, nil):
            return e
        case (nil, let n?):
            return n
        case (nil, nil):
            return nil
        }
    }

    // MARK: - Preview & Cleanup Operations

    public func previewCleanup(
        scope: MailCleanupScope,
        retentionDays: Int = SettingsHelper.DEFAULT_MAIL_RETENTION_DAYS,
        referenceDate: Date = Date()
    ) -> MailCleanupResult {
        return storage.previewCleanup(
            scope: scope,
            olderThanDays: retentionDays,
            referenceDate: referenceDate
        )
    }

    public func previewCleanupAsync(
        scope: MailCleanupScope,
        retentionDays: Int = SettingsHelper.DEFAULT_MAIL_RETENTION_DAYS,
        referenceDate: Date = Date(),
        completion: @escaping (MailCleanupResult) -> Void
    ) {
        storage.previewCleanupAsync(
            scope: scope,
            olderThanDays: retentionDays,
            referenceDate: referenceDate,
            completion: completion
        )
    }

    /// Runs an immediate manual cleanup for `scope`, updating last-cleanup timestamps and notifying observers.
    public func cleanNow(
        scope: MailCleanupScope,
        retentionDays: Int = SettingsHelper.DEFAULT_MAIL_RETENTION_DAYS,
        referenceDate: Date = Date(),
        completion: ((MailCleanupResult) -> Void)? = nil
    ) {
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let result = self.executeCleanupLocked(
                scope: scope,
                retentionDays: retentionDays,
                referenceDate: referenceDate,
                isScheduled: false
            )
            DispatchQueue.main.async {
                completion?(result)
            }
        }
    }

    /// Synchronous variant of `cleanNow`, useful for deterministic test verification.
    @discardableResult
    public func cleanNowSync(
        scope: MailCleanupScope,
        retentionDays: Int = SettingsHelper.DEFAULT_MAIL_RETENTION_DAYS,
        referenceDate: Date = Date()
    ) -> MailCleanupResult {
        return workQueue.sync {
            return executeCleanupLocked(
                scope: scope,
                retentionDays: retentionDays,
                referenceDate: referenceDate,
                isScheduled: false
            )
        }
    }

    /// Checks whether monthly automatic cleanup is enabled and due for Echomail and/or Netmail,
    /// executing cleanup for whichever scope(s) are due.
    public func runScheduledCleanupIfDue(
        now: Date = Date(),
        retentionDays: Int = SettingsHelper.DEFAULT_MAIL_RETENTION_DAYS,
        completion: ((MailCleanupResult?) -> Void)? = nil
    ) {
        let checkEcho = isMonthlyEchomailEnabled
        let checkNet = isMonthlyNetmailEnabled

        guard checkEcho || checkNet else {
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(nil)
                }
            }
            return
        }

        workQueue.async { [weak self] in
            guard let self = self else { return }
            var dueScope: MailCleanupScope = []
            if checkEcho && MailCleanupManager.isMonthlyCleanupDue(
                lastRun: self.lastCleanupDate(for: .echomail),
                now: now,
                calendar: self.calendar
            ) {
                dueScope.insert(.echomail)
            }
            if checkNet && MailCleanupManager.isMonthlyCleanupDue(
                lastRun: self.lastCleanupDate(for: .netmail),
                now: now,
                calendar: self.calendar
            ) {
                dueScope.insert(.netmail)
            }

            guard !dueScope.isEmpty else {
                if let completion = completion {
                    DispatchQueue.main.async {
                        completion(nil)
                    }
                }
                return
            }

            let result = self.executeCleanupLocked(
                scope: dueScope,
                retentionDays: retentionDays,
                referenceDate: now,
                isScheduled: true
            )
            DispatchQueue.main.async {
                completion?(result)
            }
        }
    }

    // MARK: - Internal Execution

    private func executeCleanupLocked(
        scope: MailCleanupScope,
        retentionDays: Int,
        referenceDate: Date,
        isScheduled: Bool
    ) -> MailCleanupResult {
        guard !scope.isEmpty else {
            return MailCleanupResult()
        }

        let result = storage.cleanupMessages(
            scope: scope,
            olderThanDays: retentionDays,
            referenceDate: referenceDate
        )

        recordLastCleanupDate(for: scope, date: referenceDate)

        if scope.contains(.echomail) && result.echomailRemoved > 0 {
            let format = isScheduled
                ? NSLocalizedString("Monthly cleanup: removed %d old Echomail message(s)", comment: "")
                : NSLocalizedString("Manual cleanup: removed %d old Echomail message(s)", comment: "")
            logger(String(format: format, result.echomailRemoved))
        }
        if scope.contains(.netmail) && result.netmailRemoved > 0 {
            let format = isScheduled
                ? NSLocalizedString("Monthly cleanup: removed %d old Netmail message(s)", comment: "")
                : NSLocalizedString("Manual cleanup: removed %d old Netmail message(s)", comment: "")
            logger(String(format: format, result.netmailRemoved))
        }

        postDidRunNotification()
        return result
    }

    private func recordLastCleanupDate(for scope: MailCleanupScope, date: Date) {
        if scope.contains(.echomail) {
            defaults.set(date, forKey: MailCleanupManager.lastEchomailCleanupKey)
        }
        if scope.contains(.netmail) {
            defaults.set(date, forKey: MailCleanupManager.lastNetmailCleanupKey)
        }
    }

    private func postDidRunNotification() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: MailCleanupManager.didRunCleanupNotification, object: nil)
        }
    }
}
