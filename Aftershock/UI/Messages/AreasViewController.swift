//
//  AreasViewController.swift
//  Aftershock
//
//  Lists FidoNet Echomail areas in the AfterShock Android Holo Light layout:
//  uppercase dark-maroon area tag, indented unread/total counter, right-aligned
//  area description, unread indicator dot, and clean ActionBar.
//

import UIKit
import MobileCoreServices

final class AreasViewController: UITableViewController, UIDocumentPickerDelegate {

    private var echoAreas: [MessageArea] = []
    private var cachedFontSize: CGFloat = AfterShockTheme.configuredFontSize
    private var isViewVisible = false
    private var needsReload = true
    private var overflowBarButtonItem: UIBarButtonItem?
    private lazy var emptyStateLabel: UILabel = {
        let label = UILabel()
        label.text = NSLocalizedString("No echo areas yet.\nPoll your uplink or tap ⋮ to add an echo area.", comment: "")
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = UIFont.systemFont(ofSize: 15)
        label.textColor = AfterShockTheme.secondaryText
        return label
    }()

    init() {
        super.init(style: .plain)
    }

    required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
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
        tableView.estimatedRowHeight = 62
        tableView.register(EchoAreaCell.self, forCellReuseIdentifier: EchoAreaCell.reuseIdentifier)

        AfterShockTheme.configureActionBar(for: self, title: "AfterShock", showBack: true)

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
                action: #selector(actionsTapped)
            )
        }
        overflowItem.title = overflowTitle
        overflowItem.accessibilityLabel = overflowTitle
        overflowBarButtonItem = overflowItem
        navigationItem.rightBarButtonItem = overflowItem

        let refresh = UIRefreshControl()
        refresh.tintColor = AfterShockTheme.actionBarIconTint
        refresh.addTarget(self, action: #selector(refreshPulled), for: .valueChanged)
        refreshControl = refresh

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        tableView.addGestureRecognizer(longPress)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDataOrSettingsChanged),
            name: MailStorage.didUpdateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pollStateChanged),
            name: PollManager.stateChangedNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDataOrSettingsChanged),
            name: GlobalSettings.settingsChangedNotification,
            object: nil
        )

        pollStateChanged()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isViewVisible = true
        if needsReload {
            reloadAreas()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isViewVisible = false
    }

    @objc private func handleDataOrSettingsChanged() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.handleDataOrSettingsChanged()
            }
            return
        }
        if isViewVisible {
            reloadAreas()
        } else {
            needsReload = true
        }
    }

    @objc private func reloadAreas() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.reloadAreas()
            }
            return
        }
        needsReload = false
        let newFontSize = AfterShockTheme.configuredFontSize
        let fontChanged = newFontSize != cachedFontSize
        cachedFontSize = newFontSize
        let updatedAreas = MailStorage.shared.getAreas().filter { !$0.isNetmailFolder }
        if !fontChanged && updatedAreas == echoAreas && (tableView.backgroundView != nil) == updatedAreas.isEmpty {
            return
        }
        echoAreas = updatedAreas
        tableView.reloadData()
        tableView.backgroundView = echoAreas.isEmpty ? emptyStateLabel : nil
        if #available(iOS 14.0, *) {
            overflowBarButtonItem?.menu = makeOverflowMenu()
        }
    }

    @objc private func pollStateChanged() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.pollStateChanged()
            }
            return
        }
        if !PollManager.shared.isBusy {
            refreshControl?.endRefreshing()
        }
    }

    @objc private func refreshPulled() {
        if PollManager.shared.isBusy {
            refreshControl?.endRefreshing()
            return
        }
        PollManager.shared.startPoll { [weak self] _ in
            self?.refreshControl?.endRefreshing()
            self?.reloadAreas()
        }
    }

    @available(iOS 14.0, *)
    func makeOverflowMenu() -> UIMenu {
        var actions: [UIAction] = [
            UIAction(
                title: NSLocalizedString("Add Echo Area", comment: ""),
                image: UIImage(systemName: "plus.circle")
            ) { [weak self] _ in
                self?.promptAddArea()
            },
            UIAction(
                title: NSLocalizedString("Poll uplink", comment: ""),
                image: UIImage(systemName: "arrow.triangle.2.circlepath")
            ) { [weak self] _ in
                self?.pollUplink()
            },
            UIAction(
                title: NSLocalizedString("Toss Inbound Packets", comment: ""),
                image: UIImage(systemName: "tray.and.arrow.down")
            ) { [weak self] _ in
                PollManager.shared.tossInboundNow { _ in
                    self?.reloadAreas()
                }
            },
            UIAction(
                title: NSLocalizedString("Import .PKT or Mail Bundle", comment: ""),
                image: UIImage(systemName: "doc.badge.plus")
            ) { [weak self] _ in
                self?.presentDocumentPicker()
            }
        ]
        if let dupesArea = echoAreas.first(where: { $0.isDuplicates }), dupesArea.totalCount > 0 {
            actions.append(UIAction(
                title: NSLocalizedString("Delete All Duplicates", comment: ""),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.confirmDeleteAllDuplicates(count: dupesArea.totalCount)
            })
        }
        return UIMenu(title: "", children: actions)
    }

    @objc private func actionsTapped() {
        let sheet = UIAlertController(
            title: nil,
            message: nil,
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Add Echo Area", comment: ""), style: .default, handler: { [weak self] _ in
            self?.promptAddArea()
        }))
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Poll uplink", comment: ""), style: .default, handler: { [weak self] _ in
            self?.pollUplink()
        }))
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Toss Inbound Packets", comment: ""), style: .default, handler: { [weak self] _ in
            PollManager.shared.tossInboundNow { _ in
                self?.reloadAreas()
            }
        }))
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Import .PKT or Mail Bundle", comment: ""), style: .default, handler: { [weak self] _ in
            self?.presentDocumentPicker()
        }))
        if let dupesArea = echoAreas.first(where: { $0.isDuplicates }), dupesArea.totalCount > 0 {
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Delete All Duplicates", comment: ""), style: .destructive, handler: { [weak self] _ in
                self?.confirmDeleteAllDuplicates(count: dupesArea.totalCount)
            }))
        }
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel, handler: nil))

        configurePopover(for: sheet, barButtonItem: overflowBarButtonItem)
        presentSafely(sheet)
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        let point = recognizer.location(in: tableView)
        guard let indexPath = tableView.indexPathForRow(at: point),
              indexPath.row >= 0,
              indexPath.row < echoAreas.count else { return }

        let area = echoAreas[indexPath.row]
        let sheetTitle = area.isDuplicates ? NSLocalizedString("Duplicates", comment: "") : area.tag
        let sheet = UIAlertController(title: sheetTitle, message: nil, preferredStyle: .actionSheet)
        if area.isDuplicates {
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Read All", comment: ""), style: .default, handler: { [weak self] _ in
                MailStorage.shared.markAllRead(inArea: area.tag)
                self?.reloadAreas()
            }))
            if area.totalCount > 0 {
                sheet.addAction(UIAlertAction(title: NSLocalizedString("Delete All Duplicates", comment: ""), style: .destructive, handler: { [weak self] _ in
                    self?.confirmDeleteAllDuplicates(count: area.totalCount)
                }))
            }
        } else {
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Edit Area Description", comment: ""), style: .default, handler: { [weak self] _ in
                self?.promptEditDescription(for: area)
            }))
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Read All", comment: ""), style: .default, handler: { [weak self] _ in
                MailStorage.shared.markAllRead(inArea: area.tag)
                self?.reloadAreas()
            }))
            sheet.addAction(UIAlertAction(title: NSLocalizedString("Delete", comment: ""), style: .destructive, handler: { [weak self] _ in
                MailStorage.shared.deleteArea(tag: area.tag)
                self?.reloadAreas()
            }))
        }
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel, handler: nil))

        if let cell = tableView.cellForRow(at: indexPath) {
            configurePopover(for: sheet, sourceView: cell, sourceRect: cell.bounds)
        } else {
            configurePopover(
                for: sheet,
                sourceView: tableView,
                sourceRect: CGRect(x: point.x, y: point.y, width: 1, height: 1)
            )
        }
        presentSafely(sheet)
    }

    private func confirmDeleteAllDuplicates(count: Int) {
        let alert = UIAlertController(
            title: NSLocalizedString("Delete All Duplicates", comment: ""),
            message: String(
                format: NSLocalizedString("Delete all %d duplicate echo-mail message(s)? This cannot be undone.", comment: ""),
                count
            ),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: NSLocalizedString("Delete All", comment: ""), style: .destructive, handler: { [weak self] _ in
            MailStorage.shared.deleteAllMessages(inArea: MailStorage.duplicateEchomailTag)
            self?.reloadAreas()
        }))
        presentSafely(alert)
    }

    private func pollUplink() {
        PollManager.shared.startPoll { [weak self] result in
            guard let self = self else { return }
            self.reloadAreas()
            if case .failure(let error) = result {
                let message: String
                if let se = error as? SettingsHelper.SettingsError {
                    message = SettingsHelper.getErrorMessage(error: se)
                } else {
                    message = error.localizedDescription
                }
                let alert = UIAlertController(
                    title: NSLocalizedString("Poll Failed", comment: ""),
                    message: message,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default, handler: nil))
                self.presentSafely(alert)
            }
        }
    }

    private func promptAddArea() {
        let alert = UIAlertController(
            title: NSLocalizedString("Add Echo Area", comment: ""),
            message: NSLocalizedString("Enter the FidoNet echo area tag (e.g. FIDOTEST or RU.FIDONET).", comment: ""),
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "AFTERSHOCK"
            tf.autocapitalizationType = .allCharacters
            tf.autocorrectionType = .no
        }
        alert.addTextField { tf in
            tf.placeholder = NSLocalizedString("Area Description", comment: "")
            tf.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: NSLocalizedString("Add", comment: ""), style: .default, handler: { [weak self] _ in
            guard let text = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return }
            let desc = alert.textFields?.count ?? 0 > 1 ? (alert.textFields?[1].text ?? "") : ""
            MailStorage.shared.ensureAreaExists(tag: text, description: desc)
            self?.reloadAreas()
        }))
        presentSafely(alert)
    }

    private func promptEditDescription(for area: MessageArea) {
        let alert = UIAlertController(
            title: area.tag,
            message: NSLocalizedString("Area Description", comment: ""),
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.text = area.areaDescription
            tf.placeholder = NSLocalizedString("Area Description", comment: "")
            tf.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default, handler: { [weak self] _ in
            let desc = alert.textFields?.first?.text ?? ""
            MailStorage.shared.updateAreaDescription(tag: area.tag, description: desc)
            self?.reloadAreas()
        }))
        presentSafely(alert)
    }

    private func presentDocumentPicker() {
        let types = [kUTTypeData as String, kUTTypeItem as String]
        let picker = UIDocumentPickerViewController(documentTypes: types, in: .import)
        picker.delegate = self
        presentSafely(picker)
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        PollManager.shared.importAndToss(fileURL: url) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let summary):
                self.reloadAreas()
                let msg = String(
                    format: NSLocalizedString("Processed %d packet(s): %d message(s) tossed, %d duplicate(s), %d bad.", comment: ""),
                    summary.packetsProcessed,
                    summary.messagesTossed,
                    summary.duplicatesSkipped,
                    summary.badPackets
                )
                let alert = UIAlertController(title: NSLocalizedString("Import Complete", comment: ""), message: msg, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default, handler: nil))
                self.presentSafely(alert)
            case .failure(let error):
                let alert = UIAlertController(title: NSLocalizedString("Import Failed", comment: ""), message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default, handler: nil))
                self.presentSafely(alert)
            }
        }
    }

    // MARK: - UITableViewDataSource & Delegate

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return echoAreas.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: EchoAreaCell.reuseIdentifier, for: indexPath) as! EchoAreaCell
        if indexPath.row >= 0 && indexPath.row < echoAreas.count {
            cell.configure(area: echoAreas[indexPath.row], baseFontSize: cachedFontSize)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row >= 0 && indexPath.row < echoAreas.count else { return }
        let area = echoAreas[indexPath.row]
        let listVC = MessageListViewController(areaTag: area.tag)
        navigationController?.pushViewController(listVC, animated: true)
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        guard indexPath.row >= 0 && indexPath.row < echoAreas.count else { return false }
        return !echoAreas[indexPath.row].isDuplicates
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        if editingStyle == .delete, indexPath.row >= 0 && indexPath.row < echoAreas.count {
            let area = echoAreas[indexPath.row]
            guard !area.isDuplicates else { return }
            MailStorage.shared.deleteArea(tag: area.tag)
            reloadAreas()
        }
    }
}

// MARK: - EchoAreaCell (Matches AfterShock Android Screenshot 2)

private final class EchoAreaCell: UITableViewCell {

    static let reuseIdentifier = "EchoAreaCell"

    private let unreadDot = UIView()
    private let tagLabel = UILabel()
    private let countLabel = UILabel()
    private let descriptionLabel = UILabel()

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
        unreadDot.layer.cornerRadius = 4.0
        unreadDot.isHidden = true
        unreadDot.translatesAutoresizingMaskIntoConstraints = false

        tagLabel.textColor = AfterShockTheme.echoTagMaroon
        tagLabel.numberOfLines = 1
        tagLabel.lineBreakMode = .byTruncatingTail
        tagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        tagLabel.translatesAutoresizingMaskIntoConstraints = false

        countLabel.textColor = AfterShockTheme.primaryText
        countLabel.numberOfLines = 1
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        descriptionLabel.textColor = AfterShockTheme.primaryText
        descriptionLabel.textAlignment = .right
        descriptionLabel.numberOfLines = 2
        descriptionLabel.lineBreakMode = .byWordWrapping
        descriptionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        descriptionLabel.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(unreadDot)
        contentView.addSubview(tagLabel)
        contentView.addSubview(countLabel)
        contentView.addSubview(descriptionLabel)

        NSLayoutConstraint.activate([
            unreadDot.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            unreadDot.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            unreadDot.widthAnchor.constraint(equalToConstant: 8),
            unreadDot.heightAnchor.constraint(equalToConstant: 8),

            tagLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            tagLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 32),

            countLabel.topAnchor.constraint(equalTo: tagLabel.bottomAnchor, constant: 4),
            countLabel.leadingAnchor.constraint(equalTo: tagLabel.leadingAnchor, constant: 5),
            countLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),

            descriptionLabel.leadingAnchor.constraint(greaterThanOrEqualTo: tagLabel.trailingAnchor, constant: 12),
            descriptionLabel.leadingAnchor.constraint(greaterThanOrEqualTo: countLabel.trailingAnchor, constant: 12),
            descriptionLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            descriptionLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            descriptionLabel.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 8),
            descriptionLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -8)
        ])
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(area: MessageArea, baseFontSize: CGFloat) {
        let clampedTagSize = max(14.0, min(22.0, baseFontSize + 2.0))
        let clampedDetailSize = max(12.0, min(18.0, baseFontSize))

        unreadDot.isHidden = area.unreadCount == 0
        if area.isDuplicates {
            tagLabel.text = NSLocalizedString("Duplicates", comment: "").uppercased()
            descriptionLabel.text = area.areaDescription.isEmpty
                ? NSLocalizedString("Duplicate Echomails", comment: "")
                : area.areaDescription
        } else {
            tagLabel.text = area.tag
            descriptionLabel.text = area.areaDescription
        }
        tagLabel.font = UIFont.systemFont(ofSize: clampedTagSize, weight: .regular)

        countLabel.text = "\(area.unreadCount)/\(area.totalCount)"
        countLabel.font = area.unreadCount > 0
            ? UIFont.systemFont(ofSize: clampedDetailSize, weight: .semibold)
            : UIFont.systemFont(ofSize: clampedDetailSize, weight: .regular)

        descriptionLabel.font = UIFont.systemFont(ofSize: clampedDetailSize, weight: .regular)
    }
}
