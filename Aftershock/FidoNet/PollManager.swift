//
//  PollManager.swift
//  Aftershock
//
//  Coordinates background Binkp polling and inbound FidoNet packet tossing.
//

import Foundation

public enum PollState: Equatable {
    case idle
    case polling
    case tossing
}

public enum PollManagerError: Error, LocalizedError, Equatable {
    case alreadyInProgress

    public var errorDescription: String? {
        switch self {
        case .alreadyInProgress:
            return NSLocalizedString("Poll/toss already in progress", comment: "")
        }
    }
}

public final class PollManager {

    public static let shared = PollManager()
    public static let stateChangedNotification = Notification.Name("AftershockPollStateDidChange")

    private let workQueue = DispatchQueue(label: "com.asvcorp.Aftershock.PollManager")
    private let stateLock = NSLock()
    private var _state: PollState = .idle
    private var activeClient: BinkpClient?

    public var state: PollState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _state
    }

    public var isBusy: Bool {
        return state != .idle
    }

    private init() {}

    /// Starts a Binkp poll to the configured boss node, optionally followed by packet tossing.
    public func startPoll(completion: ((Result<BinkpSessionResult, Error>) -> Void)? = nil) {
        stateLock.lock()
        if _state != .idle {
            stateLock.unlock()
            Logger.instance.log(message: NSLocalizedString("Poll/toss already in progress", comment: ""))
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(.failure(PollManagerError.alreadyInProgress))
                }
            }
            return
        }
        _state = .polling
        stateLock.unlock()
        notifyStateChanged()

        workQueue.async { [weak self] in
            guard let self = self else { return }

            do {
                let settings: InstanceSettings
                if let cached = GlobalSettings.instance.settings {
                    settings = cached
                } else {
                    try SettingsHelper.retrieveSettings()
                    guard let loaded = GlobalSettings.instance.settings else {
                        throw SettingsHelper.SettingsError.noSystemAddress
                    }
                    settings = loaded
                }

                let client = BinkpClient(settings: settings, storage: .shared)
                self.stateLock.lock()
                self.activeClient = client
                self.stateLock.unlock()

                let result = try client.poll()

                self.stateLock.lock()
                self.activeClient = nil
                self.stateLock.unlock()

                if !result.sentFiles.isEmpty {
                    MailStorage.shared.markOutboundMessagesSent()
                }

                if settings.autoTossAfterPoll && (MailStorage.shared.inboundCount() > 0 || !result.receivedFiles.isEmpty) {
                    self.setState(.tossing)
                    let processor = PacketProcessor(storage: .shared)
                    _ = processor.processInboundDirectory(settings: settings)
                }

                self.setState(.idle)
                DispatchQueue.main.async {
                    completion?(.success(result))
                }
            } catch {
                self.stateLock.lock()
                self.activeClient = nil
                self.stateLock.unlock()

                let message: String
                if let settingsError = error as? SettingsHelper.SettingsError {
                    message = String(
                        format: NSLocalizedString("Settings error: %@", comment: ""),
                        SettingsHelper.getErrorMessage(error: settingsError)
                    )
                } else {
                    message = String(
                        format: NSLocalizedString("Poll failed: %@", comment: ""),
                        error.localizedDescription
                    )
                }
                Logger.instance.log(message: message)
                self.setState(.idle)
                DispatchQueue.main.async {
                    completion?(.failure(error))
                }
            }
        }
    }

    /// Cancels an active Binkp poll if one is running.
    public func cancelPoll() {
        stateLock.lock()
        let client = activeClient
        stateLock.unlock()
        if let client = client {
            Logger.instance.log(message: NSLocalizedString("Cancelling Binkp session...", comment: ""))
            client.cancel()
        }
    }

    /// Tosses all pending packets/bundles in the inbound directory on the background queue.
    public func tossInboundNow(completion: ((PacketProcessingSummary) -> Void)? = nil) {
        stateLock.lock()
        if _state != .idle {
            stateLock.unlock()
            Logger.instance.log(message: NSLocalizedString("Poll/toss already in progress", comment: ""))
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(PacketProcessingSummary())
                }
            }
            return
        }
        _state = .tossing
        stateLock.unlock()
        notifyStateChanged()

        workQueue.async { [weak self] in
            guard let self = self else { return }
            let processor = PacketProcessor(storage: .shared)
            let summary = processor.processInboundDirectory(settings: GlobalSettings.instance.settings)
            self.setState(.idle)
            DispatchQueue.main.async {
                completion?(summary)
            }
        }
    }

    /// Imports an external `.pkt` or mail bundle and tosses it serially on the spool queue
    /// so it cannot race with an active Binkp poll or toss operation.
    public func importAndToss(
        fileURL: URL,
        completion: ((Result<PacketProcessingSummary, Error>) -> Void)? = nil
    ) {
        stateLock.lock()
        if _state != .idle {
            stateLock.unlock()
            Logger.instance.log(message: NSLocalizedString("Poll/toss already in progress", comment: ""))
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(.failure(PollManagerError.alreadyInProgress))
                }
            }
            return
        }
        _state = .tossing
        stateLock.unlock()
        notifyStateChanged()

        workQueue.async { [weak self] in
            guard let self = self else { return }
            let didStartScoped = fileURL.startAccessingSecurityScopedResource()
            defer {
                if didStartScoped {
                    fileURL.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let processor = PacketProcessor(storage: .shared)
                let summary = try processor.importAndToss(
                    fileURL: fileURL,
                    settings: GlobalSettings.instance.settings
                )
                self.setState(.idle)
                DispatchQueue.main.async {
                    completion?(.success(summary))
                }
            } catch {
                self.setState(.idle)
                DispatchQueue.main.async {
                    completion?(.failure(error))
                }
            }
        }
    }

    private func setState(_ newState: PollState) {
        stateLock.lock()
        _state = newState
        stateLock.unlock()
        notifyStateChanged()
    }

    private func notifyStateChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: PollManager.stateChangedNotification, object: nil)
        }
    }
}
