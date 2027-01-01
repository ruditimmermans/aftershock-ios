//
//  NodelistViewController.swift
//  Aftershock
//
//  Browse, search, and look up FidoNet nodes from the cached FTS-0005 nodelist,
//  either to start a Netmail message / save to Address Book (.browse) or to pick
//  a recipient directly from the message composer (.select).
//

import UIKit

final class NodelistViewController: UITableViewController, UISearchResultsUpdating {

    enum Mode {
        case browse
        case select(initialQuery: String?, onSelect: (NodelistEntry) -> Void)
    }

    private let mode: Mode
    private var zones: [Int] = []
    private var selectedZone: Int? = nil
    private var displayedEntries: [NodelistEntry] = []

    private let searchController = UISearchController(searchResultsController: nil)
    private let statusLabel = UILabel()
    private let zoneControl = UISegmentedControl()
    private let headerContainer = UIView()
    private var updateBarButton: UIBarButtonItem?
    private var hasAppliedInitialQuery = false
    private var isLoadingEntries = false
    private var searchGeneration = 0
    private var searchDebounceWorkItem: DispatchWorkItem?
    private var lastHeaderLayoutWidth: CGFloat = 0

    private var isSelectionMode: Bool {
        if case .select = mode { return true }
        return false
    }

    init(mode: Mode = .browse) {
        self.mode = mode
        super.init(style: .plain)
        self.title = isSelectionMode
            ? NSLocalizedString("Select from Nodelist", comment: "")
            : NSLocalizedString("Nodelist", comment: "")
    }

    required init?(coder aDecoder: NSCoder) {
        self.mode = .browse
        super.init(coder: aDecoder)
        self.title = NSLocalizedString("Nodelist", comment: "")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = AfterShockTheme.listBackground
        tableView.backgroundColor = AfterShockTheme.listBackground
        tableView.separatorColor = AfterShockTheme.rowSeparator

        let updateBtn = UIBarButtonItem(
            barButtonSystemItem: .refresh,
            target: self,
            action: #selector(updateNodelistTapped)
        )
        updateBtn.accessibilityLabel = NSLocalizedString("Update Nodelist Now", comment: "")
        self.updateBarButton = updateBtn

        if isSelectionMode {
            if navigationController == nil || navigationController?.viewControllers.first === self {
                navigationItem.leftBarButtonItem = UIBarButtonItem(
                    barButtonSystemItem: .cancel,
                    target: self,
                    action: #selector(cancelTapped)
                )
            }
            navigationItem.rightBarButtonItem = updateBtn
        } else {
            AfterShockTheme.configureActionBar(
                for: self,
                title: NSLocalizedString("Nodelist", comment: ""),
                showBack: true
            )
            navigationItem.rightBarButtonItem = updateBtn
        }

        setupSearchAndHeader()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(nodelistDidUpdate),
            name: NodelistManager.didUpdateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(nodelistStateDidChange),
            name: NodelistManager.stateChangedNotification,
            object: nil
        )

        if case .select(let initialQuery, _) = mode,
           let q = initialQuery?.trimmingCharacters(in: .whitespacesAndNewlines),
           !q.isEmpty,
           !hasAppliedInitialQuery {
            hasAppliedInitialQuery = true
            searchController.searchBar.text = q
        }

        reloadZonesAndData()

        // Trigger scheduled daily/weekly auto-update in background if due.
        NodelistManager.shared.updateIfDue()
    }

    deinit {
        searchDebounceWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateStatusBanner()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if abs(tableView.bounds.width - lastHeaderLayoutWidth) > 1.0 {
            lastHeaderLayoutWidth = tableView.bounds.width
            sizeTableHeaderToFit()
        }
    }

    // MARK: - Setup

    private func setupSearchAndHeader() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = NSLocalizedString("Search address, sysop, BBS, or city…", comment: "")
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

        statusLabel.font = UIFont.systemFont(ofSize: 12, weight: .regular)
        statusLabel.textColor = AfterShockTheme.secondaryText
        statusLabel.numberOfLines = 2
        statusLabel.textAlignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        zoneControl.addTarget(self, action: #selector(zoneFilterChanged), for: .valueChanged)
        zoneControl.translatesAutoresizingMaskIntoConstraints = false

        headerContainer.backgroundColor = AfterShockTheme.listBackground
        headerContainer.addSubview(statusLabel)
        headerContainer.addSubview(zoneControl)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),

            zoneControl.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            zoneControl.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            zoneControl.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),
            zoneControl.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -8)
        ])

        tableView.tableHeaderView = headerContainer
    }

    private func sizeTableHeaderToFit() {
        guard let header = tableView.tableHeaderView else { return }
        let width = tableView.bounds.width
        guard width > 0 else { return }
        let targetSize = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        let height = header.systemLayoutSizeFitting(
            targetSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        if abs(header.frame.height - height) > 1.0 || abs(header.frame.width - width) > 1.0 {
            header.frame = CGRect(x: 0, y: 0, width: width, height: height)
            tableView.tableHeaderView = header
        }
    }

    // MARK: - Data Loading & Filtering

    private func reloadZonesAndData() {
        updateStatusBanner()
        if !NodelistManager.shared.isLoadedInMemory && NodelistManager.shared.metadata != nil {
            isLoadingEntries = true
            updateEmptyState()
        }
        applyFilters(debounced: false)
    }

    private func rebuildZoneSegments() {
        zoneControl.removeAllSegments()
        zoneControl.insertSegment(withTitle: NSLocalizedString("All", comment: ""), at: 0, animated: false)
        for (idx, zone) in zones.prefix(6).enumerated() {
            zoneControl.insertSegment(withTitle: "Z\(zone)", at: idx + 1, animated: false)
        }
        if let sel = selectedZone, let zoneIdx = zones.prefix(6).firstIndex(of: sel) {
            zoneControl.selectedSegmentIndex = zoneIdx + 1
        } else {
            selectedZone = nil
            zoneControl.selectedSegmentIndex = 0
        }
        zoneControl.isHidden = zones.isEmpty
        sizeTableHeaderToFit()
    }

    private func updateStatusBanner() {
        let manager = NodelistManager.shared
        updateBarButton?.isEnabled = !manager.isUpdating

        if manager.isUpdating {
            statusLabel.text = NSLocalizedString("Updating nodelist…", comment: "")
        } else if let meta = manager.metadata {
            let formattedDate = AfterShockTheme.formatHeaderDate(meta.lastUpdated)
            statusLabel.text = String(
                format: NSLocalizedString("%@ • %d nodes • Updated %@", comment: ""),
                meta.filename,
                meta.nodeCount,
                formattedDate
            )
        } else {
            statusLabel.text = NSLocalizedString("No nodelist downloaded yet. Tap Refresh to download.", comment: "")
        }
        sizeTableHeaderToFit()
    }

    private func applyFilters(debounced: Bool = false) {
        searchDebounceWorkItem?.cancel()
        searchDebounceWorkItem = nil

        let query = searchController.searchBar.text ?? ""
        let zone = selectedZone
        searchGeneration += 1
        let expectedGeneration = searchGeneration

        let runSearch = { [weak self] in
            guard let self = self, self.searchGeneration == expectedGeneration else { return }
            NodelistManager.shared.searchAsync(query: query, zone: zone) { [weak self] availableZones, results in
                guard let self = self, self.searchGeneration == expectedGeneration else { return }
                self.isLoadingEntries = false
                if self.zones != availableZones {
                    self.zones = availableZones
                    self.rebuildZoneSegments()
                }
                self.displayedEntries = results
                self.tableView.reloadData()
                self.updateEmptyState()
            }
        }

        if debounced {
            let item = DispatchWorkItem(block: runSearch)
            searchDebounceWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
        } else {
            runSearch()
        }
    }

    private func updateEmptyState() {
        if displayedEntries.isEmpty {
            let container = UIView()
            let stack = UIStackView()
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = 14
            stack.translatesAutoresizingMaskIntoConstraints = false

            let label = UILabel()
            label.numberOfLines = 0
            label.textAlignment = .center
            label.font = UIFont.systemFont(ofSize: 15)
            label.textColor = AfterShockTheme.secondaryText

            let hasCache = NodelistManager.shared.metadata != nil
            if isLoadingEntries {
                let spinner = UIActivityIndicatorView(style: .gray)
                if #available(iOS 13.0, *) {
                    spinner.style = .medium
                }
                spinner.color = AfterShockTheme.secondaryText
                spinner.startAnimating()
                stack.addArrangedSubview(spinner)
                label.text = NSLocalizedString("Loading nodelist…", comment: "")
            } else if NodelistManager.shared.isUpdating {
                label.text = NSLocalizedString("Downloading latest FidoNet nodelist…", comment: "")
            } else if hasCache {
                label.text = NSLocalizedString("No matching nodes found in the nodelist.", comment: "")
            } else {
                label.text = NSLocalizedString("No nodelist downloaded yet.\nDownload the latest FidoNet nodelist from nodelist.fidonet.cc to look up nodes.", comment: "")
            }
            stack.addArrangedSubview(label)

            if !isLoadingEntries && !hasCache && !NodelistManager.shared.isUpdating {
                let downloadBtn = HoloButton(title: NSLocalizedString("Download Nodelist", comment: ""))
                downloadBtn.contentEdgeInsets = UIEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
                downloadBtn.addTarget(self, action: #selector(updateNodelistTapped), for: .touchUpInside)
                stack.addArrangedSubview(downloadBtn)
            }

            container.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -24),
                stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -24)
            ])
            tableView.backgroundView = container
        } else {
            tableView.backgroundView = nil
        }
    }

    // MARK: - Actions

    @objc private func cancelTapped() {
        dismiss(animated: true, completion: nil)
    }

    @objc private func zoneFilterChanged() {
        let idx = zoneControl.selectedSegmentIndex
        if idx <= 0 || idx - 1 >= zones.count {
            selectedZone = nil
        } else {
            selectedZone = zones[idx - 1]
        }
        applyFilters(debounced: false)
    }

    @objc private func updateNodelistTapped() {
        NodelistManager.shared.updateNow { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let meta):
                self.reloadZonesAndData()
                let alert = UIAlertController(
                    title: NSLocalizedString("Nodelist Updated", comment: ""),
                    message: String(
                        format: NSLocalizedString("Loaded %d FidoNet nodes from %@.", comment: ""),
                        meta.nodeCount,
                        meta.filename
                    ),
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default, handler: nil))
                self.presentSafely(alert, animated: true)
            case .failure(let error):
                self.updateStatusBanner()
                self.updateEmptyState()
                let alert = UIAlertController(
                    title: NSLocalizedString("Nodelist Update Failed", comment: ""),
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default, handler: nil))
                self.presentSafely(alert, animated: true)
            }
        }
    }

    @objc private func nodelistDidUpdate() {
        reloadZonesAndData()
    }

    @objc private func nodelistStateDidChange() {
        updateStatusBanner()
        updateEmptyState()
    }

    private func presentBrowseActions(for entry: NodelistEntry, at indexPath: IndexPath) {
        var detailLines: [String] = []
        if !entry.systemName.isEmpty {
            detailLines.append(entry.systemName)
        }
        if !entry.location.isEmpty {
            detailLines.append(entry.location)
        }
        if !entry.flags.isEmpty {
            detailLines.append(entry.flags)
        }

        let sheet = UIAlertController(
            title: "\(entry.displaySysop) (\(entry.address))",
            message: detailLines.isEmpty ? nil : detailLines.joined(separator: "\n"),
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Write Netmail", comment: ""), style: .default, handler: { [weak self] _ in
            let composeVC = ComposeMessageViewController(
                areaTag: MailStorage.netmailTag,
                replyTo: nil,
                initialRecipient: entry.toAddressBookEntry()
            )
            let nav = AfterShockNavigationController(rootViewController: composeVC)
            self?.presentSafely(nav, animated: true)
        }))
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Save to Address Book", comment: ""), style: .default, handler: { [weak self] _ in
            do {
                _ = try AddressBookStorage.shared.addIfMissing(
                    name: entry.displaySysop,
                    ftnAddress: entry.address,
                    systemName: entry.systemName,
                    notes: entry.location
                )
                let confirm = UIAlertController(
                    title: NSLocalizedString("Saved to Address Book", comment: ""),
                    message: "\(entry.displaySysop) (\(entry.address))",
                    preferredStyle: .alert
                )
                confirm.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default, handler: nil))
                self?.presentSafely(confirm, animated: true)
            } catch {
                let errAlert = UIAlertController(
                    title: NSLocalizedString("Error", comment: ""),
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                errAlert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default, handler: nil))
                self?.presentSafely(errAlert, animated: true)
            }
        }))
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Copy FTN Address", comment: ""), style: .default, handler: { _ in
            UIPasteboard.general.string = entry.address
        }))
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel, handler: nil))

        configurePopover(for: sheet, sourceView: tableView.cellForRow(at: indexPath))
        presentSafely(sheet, animated: true)
    }

    // MARK: - UISearchResultsUpdating

    func updateSearchResults(for searchController: UISearchController) {
        applyFilters(debounced: true)
    }

    // MARK: - UITableViewDataSource & Delegate

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return displayedEntries.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell: UITableViewCell
        if let dequeued = tableView.dequeueReusableCell(withIdentifier: "NodelistCell") {
            cell = dequeued
        } else {
            cell = UITableViewCell(style: .subtitle, reuseIdentifier: "NodelistCell")
            cell.backgroundColor = AfterShockTheme.listBackground
            cell.contentView.backgroundColor = AfterShockTheme.listBackground
            let selectedBg = UIView()
            selectedBg.backgroundColor = AfterShockTheme.cellSelected
            cell.selectedBackgroundView = selectedBg
            cell.textLabel?.font = UIFont.systemFont(ofSize: 16, weight: .medium)
            cell.detailTextLabel?.textColor = AfterShockTheme.secondaryText
            cell.accessoryType = isSelectionMode ? .none : .disclosureIndicator
        }

        guard displayedEntries.indices.contains(indexPath.row) else {
            cell.textLabel?.text = nil
            cell.detailTextLabel?.text = nil
            return cell
        }

        let entry = displayedEntries[indexPath.row]
        cell.textLabel?.text = "\(entry.displaySysop) — \(entry.address)"
        cell.textLabel?.textColor = entry.isDownOrHold ? AfterShockTheme.secondaryText : AfterShockTheme.primaryText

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
        cell.detailTextLabel?.text = detailParts.joined(separator: " • ")
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard displayedEntries.indices.contains(indexPath.row) else { return }
        let entry = displayedEntries[indexPath.row]

        switch mode {
        case .select(_, let onSelect):
            if searchController.isActive {
                searchController.isActive = false
            }
            onSelect(entry)
            let presenter = navigationController?.presentingViewController ?? presentingViewController
            if let presenter = presenter {
                presenter.dismiss(animated: true, completion: nil)
            } else {
                dismiss(animated: true, completion: nil)
            }
        case .browse:
            presentBrowseActions(for: entry, at: indexPath)
        }
    }
}
