//
//  GlobalSettings.swift
//  Aftershock
//
//  Created by Anatoly Vdovichev on 30/04/2019.
//  Copyright © 2019 ASVCorp. All rights reserved.
//

import Foundation

/// A holder of application settings. This class may contain
/// only validated set of settings.
public class GlobalSettings {

    public static let instance = GlobalSettings()
    public static let settingsChangedNotification = Notification.Name("AftershockSettingsDidChange")

    private let accessQueue = DispatchQueue(label: "SynchronizedGlobalSettingsAccess")

    /// timestamp of settings in user defaults
    public var defaultsSettingTimestamp = 0

    /// timestamp of settings loaded from user defaults
    public var loadedSettigsTimeStamp = 0

    private var loadedSettings: InstanceSettings?

    public var settings: InstanceSettings? {
        set(newSettings) {
            accessQueue.sync {
                loadedSettings = newSettings
                loadedSettigsTimeStamp = defaultsSettingTimestamp
            }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: GlobalSettings.settingsChangedNotification, object: nil)
            }
        }
        get {
            return accessQueue.sync {
                if defaultsSettingTimestamp > loadedSettigsTimeStamp {
                    return nil
                }
                guard let current = loadedSettings else { return nil }
                return InstanceSettings(current)
            }
        }
    }

    /// Fast, zero-copy accessors for frequently read UI/nodelist settings (avoids deep-copying InstanceSettings on every table cell).
    public var currentFontSize: Int {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.fontSize
            }
            if let f = UserDefaults.standard.string(forKey: SettingsHelper.Keys.fontSize), let parsed = Int(f), parsed > 0 {
                return parsed
            }
            return SettingsHelper.DEFAULT_FONT_SIZE
        }
    }

    public var currentUseFixedWidthFont: Bool {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.useFixedWidthFont
            }
            return SettingsHelper.readBoolValue(from: .standard, forKey: SettingsHelper.Keys.useFixedWidthFont, defaultValue: false)
        }
    }

    public var currentAppearanceMode: String {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.appearanceMode
            }
            return UserDefaults.standard.string(forKey: SettingsHelper.Keys.appearanceMode) ?? SettingsHelper.DEFAULT_APPEARANCE_MODE
        }
    }

    public var currentEnableIPv6: Bool {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.enableIPv6
            }
            return SettingsHelper.readBoolValue(
                from: .standard,
                forKey: SettingsHelper.Keys.enableIPv6,
                defaultValue: SettingsHelper.DEFAULT_ENABLE_IPV6
            )
        }
    }

    public var currentNodelistEnabled: Bool {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.nodelistEnabled
            }
            return SettingsHelper.readBoolValue(from: .standard, forKey: SettingsHelper.Keys.nodelistEnabled, defaultValue: SettingsHelper.DEFAULT_NODELIST_ENABLED)
        }
    }

    public var currentNodelistUpdateFrequency: String {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.nodelistUpdateFrequency
            }
            let raw = (UserDefaults.standard.string(forKey: SettingsHelper.Keys.nodelistUpdateFrequency) ?? SettingsHelper.DEFAULT_NODELIST_UPDATE_FREQUENCY)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return (raw == "daily" || raw == "weekly" || raw == "manual") ? raw : SettingsHelper.DEFAULT_NODELIST_UPDATE_FREQUENCY
        }
    }

    public var currentNodelistURL: String {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.nodelistURL
            }
            let raw = (UserDefaults.standard.string(forKey: SettingsHelper.Keys.nodelistURL) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? SettingsHelper.DEFAULT_NODELIST_URL : raw
        }
    }

    public var currentNotifyNetmailEnabled: Bool {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.notifyNetmailEnabled
            }
            return SettingsHelper.readBoolValue(
                from: .standard,
                forKey: SettingsHelper.Keys.notifyNetmailEnabled,
                defaultValue: SettingsHelper.DEFAULT_NOTIFY_NETMAIL_ENABLED
            )
        }
    }

    public var currentNotifyEchomailMode: String {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.notifyEchomailMode
            }
            let raw = (UserDefaults.standard.string(forKey: SettingsHelper.Keys.notifyEchomailMode) ?? SettingsHelper.DEFAULT_NOTIFY_ECHOMAIL_MODE)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return SettingsHelper.normalizedNotifyEchomailMode(raw)
        }
    }

    public var currentMonthlyCleanEchomail: Bool {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.monthlyCleanEchomail
            }
            return SettingsHelper.readBoolValue(
                from: .standard,
                forKey: SettingsHelper.Keys.monthlyCleanEchomail,
                defaultValue: SettingsHelper.DEFAULT_MONTHLY_CLEAN_ECHOMAIL
            )
        }
    }

    public var currentMonthlyCleanNetmail: Bool {
        return accessQueue.sync {
            if defaultsSettingTimestamp <= loadedSettigsTimeStamp, let current = loadedSettings {
                return current.monthlyCleanNetmail
            }
            return SettingsHelper.readBoolValue(
                from: .standard,
                forKey: SettingsHelper.Keys.monthlyCleanNetmail,
                defaultValue: SettingsHelper.DEFAULT_MONTHLY_CLEAN_NETMAIL
            )
        }
    }

    public func invalidate() {
        accessQueue.sync {
            defaultsSettingTimestamp += 1
            loadedSettings = nil
        }
    }
}
