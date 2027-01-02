//
//  MessageListViewController.swift
//  Aftershock
//
//  Displays messages in a FidoNet Netmail or Echomail area in the AfterShock Android
//  Holo Light style, sorted by date with the newest messages at the top.
//

import UIKit

final class MessageListViewController: UITableViewController {

    private let areaTag: String
    private let isNetmail: Bool
    private let isSentNetmail: Bool
    private let isNetmailFolder: Bool
    private let isDuplicates: Bool
    private var messages: [StoredMessage] = []
    private var cachedFontSize: CGFloat = AfterShockTheme.configuredFontSize
    private var didInitialScroll = false
    private var isViewVisible = false
    private var needsReload = true
    private var loadGeneration = 0
    private var deleteAllBarButtonItem: UIBarButtonItem?
    private var overflowBarButtonItem: UIBarButtonItem?

    private lazy var emptyStateLabel: UILabel = {
        let label = UILabel()
        if isSentNetmail {
            label.text = NSLocalizedString("No sent Netmail messages yet.", comment: "")
        } else if isDuplicates {
            label.text = NSLocalizedString("No duplicate echo-mail messages.", comment: "")
        } else {
            label.text = NSLocalizedString("No messages in this area yet.\nTap Compose to write a message or poll your boss node.", comment: "")
        }
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = UIFont.systemFont(ofSize: 15)
        label.textColor = AfterShockTheme.secondaryText
        return label
    }()

    init(areaTag: String) {
        let normalized = areaTag.uppercased()
        self.areaTag = normalized
        self.isNetmail = (normalized == MailStorage.netmailTag)
        self.isSentNetmail = (normalized == MailStorage.sentNetmailTag)
        self.isNetmailFolder = self.isNetmail || self.isSentNetmail
        self.isDuplicates = (normalized == MailStorage.duplicateEchomailTag)
        super.init(style: .plain)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = AfterShockTheme.listBackground
        tableView.backgroundColor = AfterShockTheme.listBackground
        tableView.separatorColor = AfterShockTheme.rowSeparator
        tableView.separatorInset = .zero
        tableView.layoutMargins = .zero
        tableView.tableFooterView = UIView()
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.register(MessageListCell.self, forCellReuseIdentifier: MessageListCell.reuseIdentifier)

        let displayTitle: String
        if isNetmail {
            displayTitle = NSLocalizedString("Netmail", comment: "")
        } else if isSentNetmail {
            displayTitle = NSLocalizedString("Sent Netmail", comment: "")
        } else if isDuplicates {
            displayTitle = NSLocalizedString("Duplicates", comment: "")
        } else {
            displayTitle = areaTag
        }
        AfterShockTheme.configureActionBar(for: self, title: displayTitle, showBack: true)

        let overflowTitle = NSLocalizedString("More options", comment: "")
        let overflowItem: UIBarButtonItem
        if #available(iOS 14.0, *) {
            overflowItem = UIBarButtonItem(
                image: AfterShockIcons.overflowMenuIcon(),
                menu: makeOverflowMenu()
            )
        } else {
            overflowItem = UIBarButtonItem(
                image: AfterShockIcons.overflowMenuIcon(),
                style: .plain,
                target: self,
                action: #selector(overflowTapped)
            )
        }
        overflowItem.title = overflowTitle
        overflowItem.accessibilityLabel = overflowTitle
        self.overflowBarButtonItem = overflowItem

        let composeTitle = NSLocalizedString("Compose", comment: "")
        let composeItem = UIBarButtonItem(
            image: AfterShockIcons.composeIcon(),
            style: .plain,
            target: self,
            action: #selector(composeTapped)
        )
        composeItem.title = composeTitle
        composeItem.accessibilityLabel = composeTitle

        if isNetmail {
            let sentItem = UIBarButtonItem(
                title: NSLocalizedString("Sent", comment: ""),
                style: .plain,
                target: self,
                action: #selector(openSentNetmailTapped)
            )
            sentItem.accessibilityLabel = NSLocalizedString("Sent Netmail", comment: "")
            navigationItem.rightBarButtonItems = [overflowItem, composeItem, sentItem]
        } else if isSentNetmail {
            let deleteAllTitle = NSLocalizedString("Delete All Sent Netmails", comment: "")
            let deleteAllItem = UIBarButtonItem(
                image: AfterShockIcons.trashIcon(),
                style: .plain,
                target: self,
                action: #selector(confirmDeleteAllTapped)
            )
            deleteAllItem.title = deleteAllTitle
            deleteAllItem.accessibilityLabel = deleteAllTitle
            deleteAllItem.isEnabled = false
            self.deleteAllBarButtonItem = deleteAllItem
            navigationItem.rightBarButtonItems = [overflowItem, deleteAllItem, composeItem]
        } else if isDuplicates {
            let deleteAllTitle = NSLocalizedString("Delete All Duplicates", comment: "")
            let deleteAllItem = UIBarButtonItem(
                image: AfterShockIcons.trashIcon(),
                style: .plain,
                target: self,
                action: #selector(confirmDeleteAllTapped)
            )
            deleteAllItem.title = deleteAllTitle
            deleteAllItem.accessibilityLabel = deleteAllTitle
            deleteAllItem.isEnabled = false
            self.deleteAllBarButtonItem = deleteAllItem
            navigationItem.rightBarButtonItems = [overflowItem, deleteAllItem]
        } else {
            navigationItem.rightBarButtonItems = [overflowItem, composeItem]
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMailStorageUpdated(_:)),
            name: MailStorage.didUpdateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSettingsChanged),
            name: GlobalSettings.settingsChangedNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        if needsReload {
            reloadMessages()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isViewVisible = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        performInitialScrollIfNeeded()
    }

    private func performInitialScrollIfNeeded() {
        guard !didInitialScroll, !messages.isEmpty, view.window != nil else { return }
        didInitialScroll = true
        tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
    }

    @objc private func handleMailStorageUpdated(_ notification: Notification) {
        if let updatedTag = notification.userInfo?[MailStorage.updatedAreaTagUserInfoKey] as? String,
           updatedTag.uppercased() != areaTag {
            return
        }
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.markDirtyOrReload()
            }
            return
        }
        markDirtyOrReload()
    }

    @objc private func handleSettingsChanged() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.markDirtyOrReload()
            }
            return
        }
        markDirtyOrReload()
    }

    private func markDirtyOrReload() {
        if isViewVisible {
            reloadMessages()
        } else {
            needsReload = true
        }
    }

    @objc private func reloadMessages() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.reloadMessages()
            }
            return
        }
        needsReload = false
        let newFontSize = AfterShockTheme.configuredFontSize
        let fontChanged = newFontSize != cachedFontSize
        cachedFontSize = newFontSize

        loadGeneration += 1
        let expectedGeneration = loadGeneration

        MailStorage.shared.getMessagesAsync(inArea: areaTag) { [weak self] loaded in
            guard let self = self, self.loadGeneration == expectedGeneration else { return }
            self.deleteAllBarButtonItem?.isEnabled = !loaded.isEmpty
            if !fontChanged && loaded == self.messages && (self.tableView.backgroundView != nil) == loaded.isEmpty {
                self.performInitialScrollIfNeeded()
                return
            }
            self.messages = loaded
            self.tableView.reloadData()
            self.tableView.backgroundView = loaded.isEmpty ? self.emptyStateLabel : nil
            if #available(iOS 14.0, *) {
                self.overflowBarButtonItem?.menu = self.makeOverflowMenu()
            }
            self.performInitialScrollIfNeeded()
        }
    }

    @objc private func openSentNetmailTapped() {
        let sentVC = MessageListViewController(areaTag: MailStorage.sentNetmailTag)
        navigationController?.pushViewController(sentVC, animated: true)
    }

    @objc private func composeTapped() {
        let targetArea = isSentNetmail ? MailStorage.netmailTag : areaTag
        let composeVC = ComposeMessageViewController(areaTag: targetArea, replyTo: nil)
        let nav = AfterShockNavigationController(rootViewController: composeVC)
        present(nav, animated: true, completion: nil)
    }

    @objc private func confirmDeleteAllTapped() {
        guard !messages.isEmpty else { return }
        let title: String
        let message: String
        if isSentNetmail {
            title = NSLocalizedString("Delete All Sent Netmails", comment: "")
            message = String(
                format: NSLocalizedString("Delete all %d sent Netmail message(s)? This cannot be undone.", comment: ""),
                messages.count
            )
        } else if isDuplicates {
            title = NSLocalizedString("Delete All Duplicates", comment: "")
            message = String(
                format: NSLocalizedString("Delete all %d duplicate echo-mail message(s)? This cannot be undone.", comment: ""),
                messages.count
            )
        } else {
            return
        }

        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: NSLocalizedString("Delete All", comment: ""), style: .destructive, handler: { [weak self] _ in
            guard let self = self else { return }
            MailStorage.shared.deleteAllMessages(inArea: self.areaTag)
            self.reloadMessages()
        }))
        present(alert, animated: true, completion: nil)
    }

    @available(iOS 14.0, *)
    func makeOverflowMenu() -> UIMenu {
        var actions: [UIAction] = []
        if isNetmail {
            actions.append(UIAction(
                title: NSLocalizedString("Sent Netmail", comment: ""),
                image: UIImage(systemName: "tray.and.arrow.up")
            ) { [weak self] _ in
                self?.openSentNetmailTapped()
            })
        }
        actions.append(UIAction(
            title: NSLocalizedString("Read All", comment: ""),
            image: UIImage(systemName: "envelope.open")
        ) { [weak self] _ in
            guard let self = self else { return }
            MailStorage.shared.markAllRead(inArea: self.areaTag)
            self.reloadMessages()
        })
        if !messages.isEmpty {
            actions.append(UIAction(
                title: NSLocalizedString("Go to Top", comment: ""),
                image: UIImage(systemName: "arrow.up.to.line")
            ) { [weak self] _ in
                guard let self = self, self.tableView.numberOfRows(inSection: 0) > 0 else { return }
                self.tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: true)
            })
            actions.append(UIAction(
                title: NSLocalizedString("Go to Bottom", comment: ""),
                image: UIImage(systemName: "arrow.down.to.line")
            ) { [weak self] _ in
                guard let self = self else { return }
                let rows = self.tableView.numberOfRows(inSection: 0)
                guard rows > 0 else { return }
                self.tableView.scrollToRow(at: IndexPath(row: rows - 1, section: 0), at: .bottom, animated: true)
            })
        }
        if isNetmailFolder {
            actions.append(UIAction(
                title: NSLocalizedString("Address Book", comment: ""),
                image: UIImage(systemName: "person.crop.rectangle.stack")
            ) { [weak self] _ in
                let abVC = AddressBookViewController(mode: .manage)
                self?.navigationController?.pushViewController(abVC, animated: true)
            })
        }
        if isSentNetmail && !messages.isEmpty {
            actions.append(UIAction(
                title: NSLocalizedString("Delete All Sent Netmails", comment: ""),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.confirmDeleteAllTapped()
            })
        } else if isDuplicates && !messages.isEmpty {
            actions.append(UIAction(
                title: NSLocalizedString("Delete All Duplicates", comment: ""),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.confirmDeleteAllTapped()
            })
        }
        return UIMenu(title: "", children: actions)
    }

    @objc private func overflowTapped() {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        if isNetmail {
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Sent Netmail", comment: ""), style: .default, handler: { [weak self] _ in
                self?.openSentNetmailTapped()
            }))
        }
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Read All", comment: ""), style: .default, handler: { [weak self] _ in
            guard let self = self else { return }
            MailStorage.shared.markAllRead(inArea: self.areaTag)
            self.reloadMessages()
        }))
        if !messages.isEmpty {
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Go to Top", comment: ""), style: .default, handler: { [weak self] _ in
                guard let self = self, self.tableView.numberOfRows(inSection: 0) > 0 else { return }
                self.tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: true)
            }))
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Go to Bottom", comment: ""), style: .default, handler: { [weak self] _ in
                guard let self = self else { return }
                let rows = self.tableView.numberOfRows(inSection: 0)
                guard rows > 0 else { return }
                self.tableView.scrollToRow(at: IndexPath(row: rows - 1, section: 0), at: .bottom, animated: true)
            }))
        }
        if isNetmailFolder {
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Address Book", comment: ""), style: .default, handler: { [weak self] _ in
                let abVC = AddressBookViewController(mode: .manage)
                self?.navigationController?.pushViewController(abVC, animated: true)
            }))
        }
        if isSentNetmail && !messages.isEmpty {
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Delete All Sent Netmails", comment: ""), style: .destructive, handler: { [weak self] _ in
                self?.confirmDeleteAllTapped()
            }))
        } else if isDuplicates && !messages.isEmpty {
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Delete All Duplicates", comment: ""), style: .destructive, handler: { [weak self] _ in
                self?.confirmDeleteAllTapped()
            }))
        }
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel, handler: nil))

        configurePopover(for: sheet, barButtonItem: overflowBarButtonItem)
        presentSafely(sheet)
    }

    // MARK: - UITableViewDataSource & Delegate

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return messages.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: MessageListCell.reuseIdentifier, for: indexPath) as! MessageListCell
        if indexPath.row >= 0 && indexPath.row < messages.count {
            let msg = messages[indexPath.row]
            cell.configure(
                message: msg,
                number: indexPath.row + 1,
                isNetmailFolder: isNetmailFolder,
                isDuplicatesFolder: isDuplicates,
                baseFontSize: cachedFontSize
            )
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row >= 0 && indexPath.row < messages.count else { return }
        let detailVC = MessageDetailViewController(messages: messages, initialIndex: indexPath.row)
        navigationController?.pushViewController(detailVC, animated: true)
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        if editingStyle == .delete, indexPath.row >= 0 && indexPath.row < messages.count {
            let msg = messages[indexPath.row]
            MailStorage.shared.deleteMessage(id: msg.id, inArea: areaTag)
            reloadMessages()
        }
    }
}

// MARK: - MessageListCell (Android AfterShock Adaptive Row)

private final class MessageListCell: UITableViewCell {

    static let reuseIdentifier = "MessageListCell"
    private static let sentPrefix = NSLocalizedString("[Sent] ", comment: "")
    private static let outboxPrefix = NSLocalizedString("[Outbox] ", comment: "")

    private let unreadDot = UIView()
    private let senderLabel = UILabel()
    private let dateLabel = UILabel()
    private let subjectLabel = UILabel()
    private let indexLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        backgroundColor = AfterShockTheme.listBackground
        contentView.backgroundColor = AfterShockTheme.listBackground
        accessoryType = .none
        separatorInset = .zero
        layoutMargins = .zero

        let selectedBg = UIView()
        selectedBg.backgroundColor = AfterShockTheme.cellSelected
        selectedBackgroundView = selectedBg

        unreadDot.backgroundColor = AfterShockTheme.unreadDot
        unreadDot.layer.cornerRadius = 3.5
        unreadDot.translatesAutoresizingMaskIntoConstraints = false

        senderLabel.textColor = AfterShockTheme.primaryText
        senderLabel.numberOfLines = 1
        senderLabel.lineBreakMode = .byTruncatingTail
        senderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        senderLabel.translatesAutoresizingMaskIntoConstraints = false

        dateLabel.textColor = AfterShockTheme.secondaryText
        dateLabel.textAlignment = .right
        dateLabel.numberOfLines = 1
        dateLabel.setContentHuggingPriority(.required, for: .horizontal)
        dateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        dateLabel.translatesAutoresizingMaskIntoConstraints = false

        subjectLabel.textColor = AfterShockTheme.echoTagMaroon
        subjectLabel.numberOfLines = 1
        subjectLabel.lineBreakMode = .byTruncatingTail
        subjectLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subjectLabel.translatesAutoresizingMaskIntoConstraints = false

        indexLabel.textColor = AfterShockTheme.secondaryText
        indexLabel.textAlignment = .right
        indexLabel.numberOfLines = 1
        indexLabel.setContentHuggingPriority(.required, for: .horizontal)
        indexLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        indexLabel.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(unreadDot)
        contentView.addSubview(senderLabel)
        contentView.addSubview(dateLabel)
        contentView.addSubview(subjectLabel)
        contentView.addSubview(indexLabel)

        NSLayoutConstraint.activate([
            unreadDot.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            unreadDot.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            unreadDot.widthAnchor.constraint(equalToConstant: 7),
            unreadDot.heightAnchor.constraint(equalToConstant: 7),

            senderLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            senderLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),

            dateLabel.centerYAnchor.constraint(equalTo: senderLabel.centerYAnchor),
            dateLabel.leadingAnchor.constraint(greaterThanOrEqualTo: senderLabel.trailingAnchor, constant: 8),
            dateLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),

            subjectLabel.topAnchor.constraint(equalTo: senderLabel.bottomAnchor, constant: 4),
            subjectLabel.leadingAnchor.constraint(equalTo: senderLabel.leadingAnchor),
            subjectLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),

            indexLabel.centerYAnchor.constraint(equalTo: subjectLabel.centerYAnchor),
            indexLabel.leadingAnchor.constraint(greaterThanOrEqualTo: subjectLabel.trailingAnchor, constant: 8),
            indexLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12)
        ])
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        message: StoredMessage,
        number: Int,
        isNetmailFolder: Bool,
        isDuplicatesFolder: Bool,
        baseFontSize: CGFloat
    ) {
        let subjSize = max(13.0, min(20.0, baseFontSize + 1.0))
        let metaSize = max(11.5, min(16.0, baseFontSize - 1.0))

        unreadDot.isHidden = message.isRead

        let prefix: String
        if isDuplicatesFolder, let origArea = message.originalAreaTag, !origArea.isEmpty {
            prefix = "[\(origArea)] "
        } else if message.isOutbound {
            prefix = message.isSent ? MessageListCell.sentPrefix : MessageListCell.outboxPrefix
        } else {
            prefix = ""
        }

        let cleanFrom = isNetmailFolder ? PacketProcessor.stripParenthesizedNumbers(from: message.fromName) : message.fromName
        let cleanTo = isNetmailFolder ? PacketProcessor.stripParenthesizedNumbers(from: message.toName) : message.toName
        let cleanSubject = isNetmailFolder ? PacketProcessor.stripParenthesizedNumbers(from: message.subject) : message.subject

        senderLabel.text = "\(cleanFrom) → \(cleanTo)"
        senderLabel.font = message.isRead
            ? UIFont.systemFont(ofSize: metaSize, weight: .regular)
            : UIFont.systemFont(ofSize: metaSize, weight: .semibold)

        dateLabel.text = AfterShockTheme.formatHeaderDate(message.date)
        dateLabel.font = UIFont.systemFont(ofSize: max(11.0, metaSize - 1.0), weight: .regular)

        subjectLabel.text = "\(prefix)\(cleanSubject)"
        subjectLabel.font = message.isRead
            ? UIFont.systemFont(ofSize: subjSize, weight: .regular)
            : UIFont.systemFont(ofSize: subjSize, weight: .semibold)

        indexLabel.text = "#\(number)"
        indexLabel.font = UIFont.systemFont(ofSize: max(11.0, metaSize - 1.0), weight: .regular)
    }
}
