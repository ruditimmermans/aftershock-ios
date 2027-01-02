//
//  ComposeMessageViewController.swift
//  Aftershock
//
//  Composes a Netmail or Echomail message (or reply), supports picking any FidoNet
//  node or point from the local Address Book, and packs an outbound Type 2+ .PKT.
//

import UIKit

final class ComposeMessageViewController: UIViewController, UITextFieldDelegate, UITextViewDelegate, UITableViewDataSource, UITableViewDelegate {

    private struct SuggestionSection {
        let title: String
        let items: [NetmailRecipientSuggestion]
    }

    private let areaTag: String
    private let replyTo: StoredMessage?
    private let forwardMessage: StoredMessage?
    private let initialRecipient: AddressBookEntry?
    private let recipientLookup: NetmailRecipientLookup

    private let toNameField = UITextField()
    private let toAddressField = UITextField()
    private let subjectField = UITextField()
    private let bodyTextView = UITextView()
    private let addressBookButton = HoloButton(title: NSLocalizedString("Address Book", comment: ""))
    private let nodelistButton = HoloButton(title: NSLocalizedString("Nodelist", comment: ""))
    private let suggestionsContainerView = UIView()
    private let suggestionsTableView = UITableView(frame: .zero, style: .plain)

    private var bodyTextViewBottomConstraint: NSLayoutConstraint?
    private var suggestionsHeightConstraint: NSLayoutConstraint?
    private var suggestionsBottomConstraint: NSLayoutConstraint?
    private var suggestionSections: [SuggestionSection] = []
    private var recipientSearchGeneration: Int = 0
    private var recipientSearchWorkItem: DispatchWorkItem?
    private var newMessageHeaderTemplate: String = ""
    private var lastRenderedNewMessageHeader: String?
    private var didApplyInitialFocus = false

    private let suggestionHeaderHeight: CGFloat = 24.0
    private let suggestionRowHeight: CGFloat = 52.0
    private let suggestionMaxHeight: CGFloat = 280.0

    private var isNetmail: Bool {
        return areaTag.uppercased() == MailStorage.netmailTag
            || areaTag.uppercased() == MailStorage.sentNetmailTag
    }

    private static let newMessageHeaderPlaceholderRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: "%(fromfirst|tofirst|to)(?:%|(?![A-Za-z0-9_]))",
            options: [.caseInsensitive]
        )
    }()

    private static let replyHeaderPlaceholderRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: "%(fromfirst|tofirst|from|to|date)(?:%|(?![A-Za-z0-9_]))",
            options: [.caseInsensitive]
        )
    }()

    static func extractFirstName(from name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.split(whereSeparator: { $0.isWhitespace }).first else {
            return ""
        }
        return String(first)
    }

    private static func expandHeaderTemplate(
        _ template: String,
        regex: NSRegularExpression?,
        resolver: (String) -> String?
    ) -> String {
        guard !template.isEmpty, let regex = regex else { return template }
        let nsTemplate = template as NSString
        let fullRange = NSRange(location: 0, length: nsTemplate.length)
        let matches = regex.matches(in: template, options: [], range: fullRange)
        guard !matches.isEmpty else { return template }

        var result = ""
        result.reserveCapacity(template.count + 16)
        var currentLocation = 0

        for match in matches {
            let matchRange = match.range
            if matchRange.location > currentLocation {
                let prefixRange = NSRange(location: currentLocation, length: matchRange.location - currentLocation)
                result.append(nsTemplate.substring(with: prefixRange))
            }
            let keyRange = match.range(at: 1)
            let key = nsTemplate.substring(with: keyRange).lowercased()
            if let replacement = resolver(key) {
                result.append(replacement)
            } else {
                result.append(nsTemplate.substring(with: matchRange))
            }
            currentLocation = matchRange.location + matchRange.length
        }

        if currentLocation < nsTemplate.length {
            let tailRange = NSRange(location: currentLocation, length: nsTemplate.length - currentLocation)
            result.append(nsTemplate.substring(with: tailRange))
        }

        return result
    }

    static func expandNewMessageHeader(template: String, recipientName: String) -> String {
        let recipientFirstName = extractFirstName(from: recipientName)
        return expandHeaderTemplate(template, regex: newMessageHeaderPlaceholderRegex) { key in
            switch key {
            case "fromfirst", "tofirst":
                return recipientFirstName
            case "to":
                return recipientName
            default:
                return nil
            }
        }
    }

    static func expandReplyHeader(
        template: String,
        fromName: String,
        toName: String,
        dateString: String
    ) -> String {
        let fromFirstName = extractFirstName(from: fromName)
        let toFirstName = extractFirstName(from: toName)
        return expandHeaderTemplate(template, regex: replyHeaderPlaceholderRegex) { key in
            switch key {
            case "fromfirst":
                return fromFirstName
            case "tofirst":
                return toFirstName
            case "from":
                return fromName
            case "to":
                return toName
            case "date":
                return dateString
            default:
                return nil
            }
        }
    }

    var currentToName: String {
        return toNameField.text ?? ""
    }

    var currentToAddress: String {
        return toAddressField.text ?? ""
    }

    var currentSubject: String {
        return subjectField.text ?? ""
    }

    var currentBodyText: String {
        return bodyTextView.text ?? ""
    }

    var hasKeyboardAccessoryView: Bool {
        return bodyTextView.inputAccessoryView != nil
            || toNameField.inputAccessoryView != nil
            || toAddressField.inputAccessoryView != nil
            || subjectField.inputAccessoryView != nil
    }

    var hasSmartPunctuationDisabled: Bool {
        return bodyTextView.smartQuotesType == .no
            && bodyTextView.smartDashesType == .no
            && subjectField.smartQuotesType == .no
            && subjectField.smartDashesType == .no
            && toNameField.smartQuotesType == .no
            && toNameField.smartDashesType == .no
    }

    var isShowingRecipientSuggestions: Bool {
        return isNetmail && !suggestionsContainerView.isHidden && !suggestionSections.isEmpty
    }

    var currentRecipientSuggestions: [NetmailRecipientSuggestion] {
        return suggestionSections.flatMap { $0.items }
    }

    var currentRecipientSuggestionSectionTitles: [String] {
        return suggestionSections.map { $0.title }
    }

    var isToNameFirstResponder: Bool {
        return toNameField.isFirstResponder
    }

    var isSubjectFirstResponder: Bool {
        return subjectField.isFirstResponder
    }

    func applyToNameInput(_ text: String, immediateLookup: Bool = false) {
        toNameField.text = text
        updateNewMessageHeader(for: text)
        if immediateLookup {
            cancelPendingRecipientSearch()
            guard isNetmail else {
                hideRecipientSuggestions()
                return
            }
            let result = recipientLookup.search(query: text)
            applyRecipientSearchResult(result)
        } else {
            scheduleRecipientLookup(for: text, debounced: false)
        }
    }

    func selectRecipientSuggestion(at indexPath: IndexPath) {
        guard indexPath.section >= 0,
              indexPath.section < suggestionSections.count,
              indexPath.row >= 0,
              indexPath.row < suggestionSections[indexPath.section].items.count else {
            return
        }
        let suggestion = suggestionSections[indexPath.section].items[indexPath.row]
        applySelectedRecipient(name: suggestion.name, address: suggestion.address)
        if (subjectField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            subjectField.becomeFirstResponder()
        } else {
            bodyTextView.becomeFirstResponder()
        }
    }

    func applyBodyInput(_ text: String, in range: NSRange) {
        if self.textView(bodyTextView, shouldChangeTextIn: range, replacementText: text) {
            let current = (bodyTextView.text ?? "") as NSString
            let safeLocation = max(0, min(range.location, current.length))
            let safeLength = max(0, min(range.length, current.length - safeLocation))
            bodyTextView.text = current.replacingCharacters(
                in: NSRange(location: safeLocation, length: safeLength),
                with: text
            )
            self.textViewDidChange(bodyTextView)
        }
    }

    func applySubjectInput(_ text: String, in range: NSRange) {
        if self.textField(subjectField, shouldChangeCharactersIn: range, replacementString: text) {
            let current = (subjectField.text ?? "") as NSString
            let safeLocation = max(0, min(range.location, current.length))
            let safeLength = max(0, min(range.length, current.length - safeLocation))
            subjectField.text = current.replacingCharacters(
                in: NSRange(location: safeLocation, length: safeLength),
                with: text
            )
        }
    }

    init(
        areaTag: String,
        replyTo: StoredMessage?,
        initialRecipient: AddressBookEntry? = nil,
        forwardMessage: StoredMessage? = nil,
        addressBook: AddressBookStorage = .shared,
        nodelistManager: NodelistManager = .shared
    ) {
        let upper = areaTag.uppercased()
        self.areaTag = (upper == MailStorage.sentNetmailTag) ? MailStorage.netmailTag : upper
        self.replyTo = replyTo
        self.initialRecipient = initialRecipient
        self.forwardMessage = forwardMessage
        self.recipientLookup = NetmailRecipientLookup(
            addressBook: addressBook,
            nodelistManager: nodelistManager
        )
        super.init(nibName: nil, bundle: nil)
        let displayArea = (self.areaTag == MailStorage.netmailTag)
            ? NSLocalizedString("Netmail", comment: "")
            : self.areaTag
        if forwardMessage != nil {
            self.title = NSLocalizedString("Forward", comment: "")
        } else {
            self.title = replyTo == nil
                ? String(format: NSLocalizedString("New in %@", comment: ""), displayArea)
                : String(format: NSLocalizedString("Reply in %@", comment: ""), displayArea)
        }
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = AfterShockTheme.screenBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel,
            target: self,
            action: #selector(cancelTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: NSLocalizedString("Send / Pack", comment: ""),
            style: .done,
            target: self,
            action: #selector(sendTapped)
        )

        setupLayout()
        prefillFields()

        if isNetmail {
            recipientLookup.preloadNodelistIfNeeded()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        focusInitialFieldIfNeeded()
    }

    private func focusInitialFieldIfNeeded() {
        guard !didApplyInitialFocus, view.window != nil else { return }
        didApplyInitialFocus = true

        if replyTo == nil && forwardMessage == nil {
            if initialRecipient == nil {
                if toNameField.becomeFirstResponder(),
                   let end = toNameField.position(from: toNameField.endOfDocument, offset: 0) {
                    toNameField.selectedTextRange = toNameField.textRange(from: end, to: end)
                }
            } else if (subjectField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                subjectField.becomeFirstResponder()
            }
        } else if forwardMessage != nil && initialRecipient == nil {
            if toNameField.becomeFirstResponder(),
               let end = toNameField.position(from: toNameField.endOfDocument, offset: 0) {
                toNameField.selectedTextRange = toNameField.textRange(from: end, to: end)
            }
        }
    }

    deinit {
        recipientSearchWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 13.0, *) {
            if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
                applyDynamicBorderColors()
            }
        }
    }

    private func applyDynamicBorderColors() {
        let border = AfterShockTheme.fieldBorder.cgColor
        toNameField.layer.borderColor = border
        toAddressField.layer.borderColor = border
        subjectField.layer.borderColor = border
        bodyTextView.layer.borderColor = border
        suggestionsTableView.layer.borderColor = border
    }

    private func setupLayout() {
        let fontSize = AfterShockTheme.configuredFontSize
        let editorFont = AfterShockTheme.messageFont(size: fontSize)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Row 1: To Name + Address Book picker button
        let toRow = UIStackView()
        toRow.axis = .horizontal
        toRow.spacing = 8
        toRow.alignment = .fill

        configureField(
            toNameField,
            placeholder: NSLocalizedString("To (Name)", comment: ""),
            keyboard: .default,
            font: editorFont,
            fontSize: fontSize
        )
        toNameField.returnKeyType = .next
        toNameField.clearButtonMode = .whileEditing
        toNameField.delegate = self
        toNameField.addTarget(self, action: #selector(toNameDidChange), for: .editingChanged)

        let buttonFontSize = max(14.0, min(fontSize, 20.0))
        addressBookButton.titleLabel?.font = UIFont.systemFont(ofSize: buttonFontSize, weight: .regular)
        addressBookButton.titleLabel?.adjustsFontSizeToFitWidth = true
        addressBookButton.titleLabel?.minimumScaleFactor = 0.75
        addressBookButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        addressBookButton.setContentHuggingPriority(.required, for: .horizontal)
        addressBookButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        addressBookButton.addTarget(self, action: #selector(openAddressBookTapped), for: .touchUpInside)

        toRow.addArrangedSubview(toNameField)
        toRow.addArrangedSubview(addressBookButton)
        stack.addArrangedSubview(toRow)

        // Row 2 (Netmail only): Destination FTN Address + Nodelist lookup button
        if isNetmail {
            let addrRow = UIStackView()
            addrRow.axis = .horizontal
            addrRow.spacing = 8
            addrRow.alignment = .fill

            configureField(
                toAddressField,
                placeholder: NSLocalizedString("Destination FTN Address (e.g. 2:292/854)", comment: ""),
                keyboard: .numbersAndPunctuation,
                font: editorFont,
                fontSize: fontSize
            )
            toAddressField.autocapitalizationType = .none
            toAddressField.autocorrectionType = .no
            toAddressField.returnKeyType = .next
            toAddressField.delegate = self

            nodelistButton.titleLabel?.font = UIFont.systemFont(ofSize: buttonFontSize, weight: .regular)
            nodelistButton.titleLabel?.adjustsFontSizeToFitWidth = true
            nodelistButton.titleLabel?.minimumScaleFactor = 0.75
            nodelistButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
            nodelistButton.setContentHuggingPriority(.required, for: .horizontal)
            nodelistButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            nodelistButton.addTarget(self, action: #selector(openNodelistTapped), for: .touchUpInside)

            addrRow.addArrangedSubview(toAddressField)
            addrRow.addArrangedSubview(nodelistButton)
            stack.addArrangedSubview(addrRow)
        }

        // Row 3: Subject
        configureField(
            subjectField,
            placeholder: NSLocalizedString("Subject", comment: ""),
            keyboard: .default,
            font: editorFont,
            fontSize: fontSize
        )
        subjectField.returnKeyType = .next
        subjectField.delegate = self
        stack.addArrangedSubview(subjectField)

        // Message body editor (no keyboard accessory bar so the editor stays clearly visible)
        bodyTextView.font = editorFont
        bodyTextView.backgroundColor = AfterShockTheme.fieldBackground
        bodyTextView.textColor = AfterShockTheme.primaryText
        bodyTextView.layer.borderWidth = 1.0
        bodyTextView.layer.borderColor = AfterShockTheme.fieldBorder.cgColor
        bodyTextView.layer.cornerRadius = 2.0
        bodyTextView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        bodyTextView.alwaysBounceVertical = true
        bodyTextView.keyboardDismissMode = .interactive
        bodyTextView.smartQuotesType = .no
        bodyTextView.smartDashesType = .no
        bodyTextView.delegate = self
        bodyTextView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(stack)
        view.addSubview(bodyTextView)

        let guide = view.safeAreaLayoutGuide
        let bottomConstraint = bodyTextView.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -10)
        self.bodyTextViewBottomConstraint = bottomConstraint

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),

            bodyTextView.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 10),
            bodyTextView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            bodyTextView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            bottomConstraint
        ])

        if isNetmail {
            suggestionsContainerView.isHidden = true
            suggestionsContainerView.backgroundColor = .clear
            suggestionsContainerView.layer.shadowColor = UIColor.black.cgColor
            suggestionsContainerView.layer.shadowOpacity = 0.18
            suggestionsContainerView.layer.shadowRadius = 6.0
            suggestionsContainerView.layer.shadowOffset = CGSize(width: 0, height: 3)
            suggestionsContainerView.translatesAutoresizingMaskIntoConstraints = false

            suggestionsTableView.dataSource = self
            suggestionsTableView.delegate = self
            suggestionsTableView.backgroundColor = AfterShockTheme.fieldBackground
            suggestionsTableView.separatorColor = AfterShockTheme.rowSeparator
            suggestionsTableView.separatorInset = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
            suggestionsTableView.keyboardDismissMode = .none
            suggestionsTableView.tableFooterView = UIView()
            suggestionsTableView.rowHeight = suggestionRowHeight
            suggestionsTableView.layer.cornerRadius = 4.0
            suggestionsTableView.layer.borderWidth = 1.0
            suggestionsTableView.layer.borderColor = AfterShockTheme.fieldBorder.cgColor
            suggestionsTableView.clipsToBounds = true
            suggestionsTableView.accessibilityIdentifier = "RecipientSuggestionsTableView"
            if #available(iOS 15.0, *) {
                suggestionsTableView.sectionHeaderTopPadding = 0
            }
            suggestionsTableView.translatesAutoresizingMaskIntoConstraints = false

            suggestionsContainerView.addSubview(suggestionsTableView)
            view.addSubview(suggestionsContainerView)

            let heightConstraint = suggestionsContainerView.heightAnchor.constraint(equalToConstant: 0)
            heightConstraint.priority = .defaultHigh
            self.suggestionsHeightConstraint = heightConstraint

            let suggBottomConstraint = suggestionsContainerView.bottomAnchor.constraint(
                lessThanOrEqualTo: guide.bottomAnchor,
                constant: -8
            )
            self.suggestionsBottomConstraint = suggBottomConstraint

            NSLayoutConstraint.activate([
                suggestionsTableView.topAnchor.constraint(equalTo: suggestionsContainerView.topAnchor),
                suggestionsTableView.leadingAnchor.constraint(equalTo: suggestionsContainerView.leadingAnchor),
                suggestionsTableView.trailingAnchor.constraint(equalTo: suggestionsContainerView.trailingAnchor),
                suggestionsTableView.bottomAnchor.constraint(equalTo: suggestionsContainerView.bottomAnchor),

                suggestionsContainerView.topAnchor.constraint(equalTo: toRow.bottomAnchor, constant: 4),
                suggestionsContainerView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
                suggestionsContainerView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
                heightConstraint,
                suggBottomConstraint
            ])
        }
    }

    private func configureField(
        _ field: UITextField,
        placeholder: String,
        keyboard: UIKeyboardType,
        font: UIFont,
        fontSize: CGFloat
    ) {
        field.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: AfterShockTheme.secondaryText, .font: font]
        )
        field.keyboardType = keyboard
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.borderStyle = .none
        field.backgroundColor = AfterShockTheme.fieldBackground
        field.textColor = AfterShockTheme.primaryText
        field.layer.borderWidth = 1.0
        field.layer.borderColor = AfterShockTheme.fieldBorder.cgColor
        field.layer.cornerRadius = 2.0
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1))
        field.leftViewMode = .always
        field.font = font
        let fieldHeight = max(36.0, ceil(fontSize * 1.65) + 12.0)
        field.heightAnchor.constraint(equalToConstant: fieldHeight).isActive = true
    }

    private func prefillFields() {
        let settings = GlobalSettings.instance.settings
        let raw: SettingsHelper.RawSettings? = settings == nil ? SettingsHelper.loadRawSettings() : nil

        let newMessageHeader = FidoCodepage.normalizeForFidoNet(settings?.newMessageHeader ?? (raw?.newMessageHeader ?? ""))
        let replyHeader = FidoCodepage.normalizeForFidoNet(settings?.replyHeader ?? (raw?.replyHeader ?? ""))
        let signature = FidoCodepage.normalizeForFidoNet(settings?.signature ?? (raw?.signature ?? ""))
        let tearlineSetting = FidoCodepage.normalizeForFidoNet(settings?.tearline ?? (raw?.tearline ?? ""))
        let originSetting = FidoCodepage.normalizeForFidoNet(settings?.origin ?? (raw?.origin ?? ""))
        let stationName = FidoCodepage.normalizeForFidoNet(settings?.stationName ?? (raw?.stationName ?? ""))

        var primaryAddr = settings?.primaryAddress
        if primaryAddr == nil, let rawAddrs = raw?.ftnAddrs {
            let firstToken = rawAddrs
                .replacingOccurrences(of: ",", with: " ")
                .split(whereSeparator: { $0.isWhitespace })
                .first
            if let token = firstToken {
                primaryAddr = try? FTNAddress(address: String(token))
            }
        }

        let formattedTearline = PacketProcessor.formattedTearline(tearlineSetting: tearlineSetting)
        let formattedOrigin = PacketProcessor.formattedOriginLine(
            originSetting: originSetting,
            stationName: stationName,
            address: primaryAddr
        )

        var cursorOffset: Int?

        if let forwarded = forwardMessage {
            let cleanFromName = (forwarded.areaTag.uppercased() == MailStorage.netmailTag || forwarded.areaTag.uppercased() == MailStorage.sentNetmailTag)
                ? PacketProcessor.stripParenthesizedNumbers(from: forwarded.fromName)
                : forwarded.fromName
            let cleanToName = (forwarded.areaTag.uppercased() == MailStorage.netmailTag || forwarded.areaTag.uppercased() == MailStorage.sentNetmailTag)
                ? PacketProcessor.stripParenthesizedNumbers(from: forwarded.toName)
                : forwarded.toName
            let cleanSubject = (forwarded.areaTag.uppercased() == MailStorage.netmailTag || forwarded.areaTag.uppercased() == MailStorage.sentNetmailTag)
                ? PacketProcessor.stripParenthesizedNumbers(from: forwarded.subject)
                : forwarded.subject

            if let recipient = initialRecipient {
                toNameField.text = recipient.name
                if isNetmail {
                    toAddressField.text = recipient.displayAddress
                }
            } else {
                toNameField.text = isNetmail ? "" : "All"
                if isNetmail {
                    toAddressField.text = ""
                }
            }
            if cleanSubject.lowercased().hasPrefix("fwd:") {
                subjectField.text = cleanSubject
            } else {
                subjectField.text = "Fwd: \(cleanSubject)"
            }

            let sourceArea = forwarded.originalAreaTag ?? forwarded.areaTag
            var lines = [String]()
            lines.append("* Forwarded from area '\(sourceArea)'")
            lines.append("* Originally by: \(cleanFromName) (\(forwarded.fromAddress))")
            lines.append("* Originally to: \(cleanToName)")
            lines.append("* Original date: \(forwarded.dateString)")
            lines.append("")
            let rawForwardBody = (forwarded.areaTag.uppercased() == MailStorage.netmailTag && !forwarded.isOutbound)
                ? PacketProcessor.stripParenthesizedNumbersInBody(forwarded.body)
                : forwarded.body
            let neutralizedBody = rawForwardBody
                .components(separatedBy: "\n")
                .map { line -> String in
                    if line.hasPrefix("---") {
                        return "-+-" + String(line.dropFirst(3))
                    }
                    if line.hasPrefix(" * Origin:") {
                        return " + Origin:" + String(line.dropFirst(10))
                    }
                    return line
                }
                .joined(separator: "\n")
            lines.append(neutralizedBody)
            lines.append("")
            cursorOffset = (lines.joined(separator: "\n") as NSString).length
            if !signature.isEmpty {
                lines.append(signature)
            }
            lines.append(formattedTearline)
            lines.append(formattedOrigin)
            bodyTextView.text = lines.joined(separator: "\n")
        } else if let original = replyTo {
            let isOriginalNetmail = original.areaTag.uppercased() == MailStorage.netmailTag
                || original.areaTag.uppercased() == MailStorage.sentNetmailTag
            let cleanFromName = isOriginalNetmail
                ? PacketProcessor.stripParenthesizedNumbers(from: original.fromName)
                : original.fromName
            let cleanToName = isOriginalNetmail
                ? PacketProcessor.stripParenthesizedNumbers(from: original.toName)
                : original.toName
            let cleanSubject = isOriginalNetmail
                ? PacketProcessor.stripParenthesizedNumbers(from: original.subject)
                : original.subject

            toNameField.text = cleanFromName
            if isNetmail {
                toAddressField.text = original.fromAddress
            }
            if cleanSubject.lowercased().hasPrefix("re:") {
                subjectField.text = cleanSubject
            } else {
                subjectField.text = "Re: \(cleanSubject)"
            }

            var lines = [String]()
            if !replyHeader.isEmpty {
                let expanded = ComposeMessageViewController.expandReplyHeader(
                    template: replyHeader,
                    fromName: cleanFromName,
                    toName: cleanToName,
                    dateString: original.dateString
                )
                lines.append(expanded)
            } else {
                lines.append(String(format: NSLocalizedString("Hello %@!", comment: ""), cleanFromName))
            }
            lines.append("")

            let originalBody = (isOriginalNetmail && !original.isOutbound)
                ? PacketProcessor.stripParenthesizedNumbersInBody(original.body)
                : original.body
            let initials = extractInitials(from: cleanFromName)
            for line in originalBody.components(separatedBy: "\n") {
                if line.hasPrefix("---") || line.hasPrefix(" * Origin:") { break }
                if line.isEmpty { continue }
                lines.append(" \(initials)> \(line)")
            }
            lines.append("")
            cursorOffset = (lines.joined(separator: "\n") as NSString).length
            lines.append("")
            if !signature.isEmpty {
                lines.append(signature)
            }
            lines.append(formattedTearline)
            lines.append(formattedOrigin)
            bodyTextView.text = lines.joined(separator: "\n")
        } else {
            if let recipient = initialRecipient {
                toNameField.text = recipient.name
                if isNetmail {
                    toAddressField.text = recipient.displayAddress
                }
            } else {
                toNameField.text = isNetmail ? "" : "All"
                if isNetmail {
                    toAddressField.text = ""
                }
            }

            var lines = [String]()
            if !newMessageHeader.isEmpty {
                let recipientName = toNameField.text ?? ""
                let renderedHeader = ComposeMessageViewController.expandNewMessageHeader(
                    template: newMessageHeader,
                    recipientName: recipientName
                )
                newMessageHeaderTemplate = newMessageHeader
                lastRenderedNewMessageHeader = renderedHeader
                lines.append(renderedHeader)
                lines.append("")
                cursorOffset = (lines.joined(separator: "\n") as NSString).length
            } else {
                newMessageHeaderTemplate = ""
                lastRenderedNewMessageHeader = nil
                cursorOffset = 0
            }
            lines.append("")
            if !signature.isEmpty {
                lines.append(signature)
            }
            lines.append(formattedTearline)
            lines.append(formattedOrigin)
            bodyTextView.text = lines.joined(separator: "\n")
        }

        if let offset = cursorOffset {
            let maxLen = (bodyTextView.text as NSString).length
            bodyTextView.selectedRange = NSRange(location: min(offset, maxLen), length: 0)
        }
    }

    func applySelectedRecipient(name: String, address: String?) {
        cancelPendingRecipientSearch()
        hideRecipientSuggestions()
        toNameField.text = name
        if isNetmail, let address = address {
            toAddressField.text = address
        }
        updateNewMessageHeader(for: name)
    }

    private func handleToNameEdited() {
        let text = toNameField.text ?? ""
        updateNewMessageHeader(for: text)
        scheduleRecipientLookup(for: text, debounced: true)
    }

    private func cancelPendingRecipientSearch() {
        recipientSearchWorkItem?.cancel()
        recipientSearchWorkItem = nil
        recipientSearchGeneration += 1
    }

    private func hideRecipientSuggestions() {
        let hadSuggestions = !suggestionSections.isEmpty || !suggestionsContainerView.isHidden
        suggestionSections = []
        suggestionsHeightConstraint?.constant = 0
        suggestionsContainerView.isHidden = true
        if hadSuggestions {
            suggestionsTableView.reloadData()
        }
    }

    private func scheduleRecipientLookup(for query: String, debounced: Bool = true) {
        guard isNetmail else { return }
        cancelPendingRecipientSearch()
        let expectedGeneration = recipientSearchGeneration

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hideRecipientSuggestions()
            return
        }

        let executeSearch = { [weak self] in
            guard let self = self, self.recipientSearchGeneration == expectedGeneration else { return }
            self.recipientLookup.searchAsync(query: trimmed) { [weak self] result in
                guard let self = self, self.recipientSearchGeneration == expectedGeneration else { return }
                self.applyRecipientSearchResult(result)
            }
        }

        if debounced {
            let item = DispatchWorkItem(block: executeSearch)
            recipientSearchWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: item)
        } else {
            executeSearch()
        }
    }

    private func applyRecipientSearchResult(_ result: NetmailRecipientSearchResult) {
        var sections: [SuggestionSection] = []
        if !result.addressBookMatches.isEmpty {
            sections.append(SuggestionSection(
                title: NSLocalizedString("Address Book", comment: ""),
                items: result.addressBookMatches
            ))
        }
        if !result.nodelistMatches.isEmpty {
            sections.append(SuggestionSection(
                title: NSLocalizedString("Nodelist", comment: ""),
                items: result.nodelistMatches
            ))
        }

        guard !sections.isEmpty else {
            hideRecipientSuggestions()
            return
        }

        suggestionSections = sections
        let totalRows = sections.reduce(0) { $0 + $1.items.count }
        let desiredHeight = CGFloat(sections.count) * suggestionHeaderHeight
            + CGFloat(totalRows) * suggestionRowHeight
        suggestionsHeightConstraint?.constant = min(desiredHeight, suggestionMaxHeight)
        suggestionsTableView.reloadData()
        suggestionsTableView.contentOffset = .zero
        suggestionsContainerView.isHidden = false
        view.bringSubviewToFront(suggestionsContainerView)
    }

    private func updateNewMessageHeader(for recipientName: String) {
        guard replyTo == nil, forwardMessage == nil else { return }
        guard !newMessageHeaderTemplate.isEmpty,
              let previousHeader = lastRenderedNewMessageHeader else {
            return
        }

        let updatedHeader = ComposeMessageViewController.expandNewMessageHeader(
            template: newMessageHeaderTemplate,
            recipientName: recipientName
        )
        guard updatedHeader != previousHeader else { return }

        let currentBody = bodyTextView.text ?? ""
        guard currentBody.hasPrefix(previousHeader) else { return }

        let oldRange = bodyTextView.selectedRange
        let previousLen = (previousHeader as NSString).length
        let updatedLen = (updatedHeader as NSString).length
        let delta = updatedLen - previousLen

        let suffix = String(currentBody.dropFirst(previousHeader.count))
        bodyTextView.text = updatedHeader + suffix
        lastRenderedNewMessageHeader = updatedHeader

        let newMaxLen = (bodyTextView.text as NSString).length
        let newLocation: Int
        if oldRange.location >= previousLen {
            newLocation = max(0, min(newMaxLen, oldRange.location + delta))
        } else {
            newLocation = max(0, min(newMaxLen, updatedLen))
        }
        let newLength = max(0, min(newMaxLen - newLocation, oldRange.length))
        bodyTextView.selectedRange = NSRange(location: newLocation, length: newLength)
    }

    private func extractInitials(from name: String) -> String {
        let parts = name.split(whereSeparator: { $0.isWhitespace })
        let chars = parts.compactMap { $0.first }
        return chars.isEmpty ? "F" : String(chars.prefix(2))
    }

    // MARK: - UITextFieldDelegate

    func textFieldDidBeginEditing(_ textField: UITextField) {
        if textField === toNameField {
            guard isNetmail else { return }
            let trimmedAddress = (toAddressField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedName = (toNameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedAddress.isEmpty && !trimmedName.isEmpty {
                scheduleRecipientLookup(for: trimmedName, debounced: false)
            }
        } else {
            cancelPendingRecipientSearch()
            hideRecipientSuggestions()
        }
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        if textField === toNameField {
            cancelPendingRecipientSearch()
            hideRecipientSuggestions()
        }
    }

    func textField(
        _ textField: UITextField,
        shouldChangeCharactersIn range: NSRange,
        replacementString string: String
    ) -> Bool {
        guard textField.markedTextRange == nil, !string.isEmpty else {
            return true
        }
        let normalized = FidoCodepage.normalizeForFidoNet(string)
        guard normalized != string else {
            return true
        }
        if let start = textField.position(from: textField.beginningOfDocument, offset: range.location),
           let end = textField.position(from: start, offset: range.length),
           let textRange = textField.textRange(from: start, to: end) {
            textField.replace(textRange, withText: normalized)
        } else {
            let current = (textField.text ?? "") as NSString
            let safeLocation = max(0, min(range.location, current.length))
            let safeLength = max(0, min(range.length, current.length - safeLocation))
            textField.text = current.replacingCharacters(
                in: NSRange(location: safeLocation, length: safeLength),
                with: normalized
            )
        }
        if textField === toNameField {
            handleToNameEdited()
        }
        return false
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === toNameField {
            cancelPendingRecipientSearch()
            hideRecipientSuggestions()
            if isNetmail {
                toAddressField.becomeFirstResponder()
            } else {
                subjectField.becomeFirstResponder()
            }
        } else if textField === toAddressField {
            subjectField.becomeFirstResponder()
        } else if textField === subjectField {
            bodyTextView.becomeFirstResponder()
        } else {
            textField.resignFirstResponder()
        }
        return true
    }

    // MARK: - UITextViewDelegate

    func textViewDidBeginEditing(_ textView: UITextView) {
        cancelPendingRecipientSearch()
        hideRecipientSuggestions()
    }

    func textView(
        _ textView: UITextView,
        shouldChangeTextIn range: NSRange,
        replacementText text: String
    ) -> Bool {
        guard textView.markedTextRange == nil, !text.isEmpty else {
            return true
        }
        let normalized = FidoCodepage.normalizeForFidoNet(text)
        guard normalized != text else {
            return true
        }
        if let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
           let end = textView.position(from: start, offset: range.length),
           let textRange = textView.textRange(from: start, to: end) {
            textView.replace(textRange, withText: normalized)
        } else {
            let current = (textView.text ?? "") as NSString
            let safeLocation = max(0, min(range.location, current.length))
            let safeLength = max(0, min(range.length, current.length - safeLocation))
            let updated = current.replacingCharacters(
                in: NSRange(location: safeLocation, length: safeLength),
                with: normalized
            )
            textView.text = updated
            let newCursor = min(safeLocation + (normalized as NSString).length, (updated as NSString).length)
            textView.selectedRange = NSRange(location: newCursor, length: 0)
        }
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        guard textView.markedTextRange == nil else { return }
        let current = textView.text ?? ""
        let normalized = FidoCodepage.normalizeForFidoNet(current)
        guard normalized != current else { return }

        let oldRange = textView.selectedRange
        let nsCurrent = current as NSString
        let prefixLen = max(0, min(oldRange.location, nsCurrent.length))
        let normalizedPrefixLen = (FidoCodepage.normalizeForFidoNet(nsCurrent.substring(to: prefixLen)) as NSString).length
        let maxLen = (normalized as NSString).length

        textView.text = normalized
        textView.selectedRange = NSRange(location: min(normalizedPrefixLen, maxLen), length: 0)
    }

    // MARK: - UITableViewDataSource & UITableViewDelegate (Recipient Suggestions)

    func numberOfSections(in tableView: UITableView) -> Int {
        return suggestionSections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard suggestionSections.indices.contains(section) else { return 0 }
        return suggestionSections[section].items.count
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        return suggestionHeaderHeight
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard suggestionSections.indices.contains(section) else { return nil }
        let header = UIView()
        header.backgroundColor = AfterShockTheme.actionBarBackground

        let label = UILabel()
        label.text = suggestionSections[section].title.uppercased()
        label.font = UIFont.systemFont(ofSize: 11, weight: .semibold)
        label.textColor = AfterShockTheme.secondaryText
        label.translatesAutoresizingMaskIntoConstraints = false

        let separator = UIView()
        separator.backgroundColor = AfterShockTheme.rowSeparator
        separator.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(label)
        header.addSubview(separator)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            separator.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5)
        ])
        return header
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell: UITableViewCell
        if let dequeued = tableView.dequeueReusableCell(withIdentifier: "RecipientSuggestionCell") {
            cell = dequeued
        } else {
            cell = UITableViewCell(style: .subtitle, reuseIdentifier: "RecipientSuggestionCell")
            cell.backgroundColor = AfterShockTheme.fieldBackground
            cell.contentView.backgroundColor = AfterShockTheme.fieldBackground
            let selectedBg = UIView()
            selectedBg.backgroundColor = AfterShockTheme.cellSelected
            cell.selectedBackgroundView = selectedBg
            cell.textLabel?.font = UIFont.systemFont(ofSize: 15, weight: .medium)
            cell.detailTextLabel?.font = UIFont.systemFont(ofSize: 12, weight: .regular)
            cell.detailTextLabel?.textColor = AfterShockTheme.secondaryText
        }

        guard suggestionSections.indices.contains(indexPath.section),
              suggestionSections[indexPath.section].items.indices.contains(indexPath.row) else {
            cell.textLabel?.text = nil
            cell.detailTextLabel?.text = nil
            return cell
        }

        let suggestion = suggestionSections[indexPath.section].items[indexPath.row]
        cell.textLabel?.text = "\(suggestion.name) — \(suggestion.address)"
        cell.textLabel?.textColor = suggestion.isDownOrHold
            ? AfterShockTheme.secondaryText
            : AfterShockTheme.primaryText
        cell.detailTextLabel?.text = suggestion.detail
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        selectRecipientSuggestion(at: indexPath)
    }

    // MARK: - Actions

    @objc private func toNameDidChange() {
        handleToNameEdited()
    }

    @objc private func openAddressBookTapped() {
        cancelPendingRecipientSearch()
        hideRecipientSuggestions()
        view.endEditing(true)
        let picker = AddressBookViewController(mode: .select(onSelect: { [weak self] entry in
            self?.applySelectedRecipient(name: entry.name, address: entry.displayAddress)
        }))
        let nav = AfterShockNavigationController(rootViewController: picker)
        presentSafely(nav, animated: true)
    }

    @objc private func openNodelistTapped() {
        cancelPendingRecipientSearch()
        hideRecipientSuggestions()
        view.endEditing(true)
        let trimmedAddress = (toAddressField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = (toNameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let initialQuery = (trimmedAddress.isEmpty && !trimmedName.isEmpty) ? trimmedName : nil
        let picker = NodelistViewController(mode: .select(initialQuery: initialQuery, onSelect: { [weak self] entry in
            self?.applySelectedRecipient(name: entry.displaySysop, address: entry.address)
        }))
        let nav = AfterShockNavigationController(rootViewController: picker)
        presentSafely(nav, animated: true)
    }

    @objc private func cancelTapped() {
        dismiss(animated: true, completion: nil)
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let endFrame = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
            return
        }
        let keyboardInView = view.convert(endFrame, from: nil)
        let overlap = max(0, view.bounds.maxY - keyboardInView.minY)
        let bottomOffset = max(0, overlap - view.safeAreaInsets.bottom)
        updateEditorBottomOffset(bottomOffset, userInfo: userInfo)
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        updateEditorBottomOffset(0, userInfo: notification.userInfo)
    }

    private func updateEditorBottomOffset(_ bottomOffset: CGFloat, userInfo: [AnyHashable: Any]?) {
        bodyTextViewBottomConstraint?.constant = -(bottomOffset + 10)
        suggestionsBottomConstraint?.constant = -(bottomOffset + 8)
        bodyTextView.contentInset.bottom = 0
        bodyTextView.scrollIndicatorInsets.bottom = 0

        guard isViewLoaded, view.window != nil else { return }

        let duration = (userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let curveRaw = (userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
        let options = UIView.AnimationOptions(rawValue: curveRaw << 16)

        UIView.animate(withDuration: duration, delay: 0, options: options, animations: { [weak self] in
            self?.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            guard let self = self,
                  self.isViewLoaded,
                  self.view.window != nil,
                  self.bodyTextView.isFirstResponder else {
                return
            }
            let textLen = (self.bodyTextView.text as NSString?)?.length ?? 0
            let sel = self.bodyTextView.selectedRange
            let loc = max(0, min(sel.location, textLen))
            let len = max(0, min(sel.length, textLen - loc))
            self.bodyTextView.scrollRangeToVisible(NSRange(location: loc, length: len))
        })
    }

    @objc private func sendTapped() {
        view.endEditing(true)

        let settings: InstanceSettings
        if let cached = GlobalSettings.instance.settings {
            settings = cached
        } else {
            do {
                try SettingsHelper.retrieveSettings()
                guard let loaded = GlobalSettings.instance.settings else {
                    showError(NSLocalizedString("Please configure your FidoNet settings first.", comment: ""))
                    return
                }
                settings = loaded
            } catch let err as SettingsHelper.SettingsError {
                showError(SettingsHelper.getErrorMessage(error: err))
                return
            } catch {
                showError(error.localizedDescription)
                return
            }
        }

        let toName = (toNameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !toName.isEmpty else {
            showError(NSLocalizedString("Recipient name cannot be empty.", comment: ""))
            return
        }

        var destAddr: FTNAddress?
        if isNetmail {
            let addrText = (toAddressField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                destAddr = try FTNAddress(address: addrText)
            } catch {
                showError(NSLocalizedString("Invalid destination FTN address.", comment: ""))
                return
            }
        }

        let subject = (subjectField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !subject.isEmpty else {
            showError(NSLocalizedString("Subject cannot be empty.", comment: ""))
            return
        }

        let body = bodyTextView.text ?? ""
        let processor = PacketProcessor(storage: .shared)

        do {
            let packed = try processor.composeAndPackMessage(
                areaTag: areaTag,
                toName: toName,
                destAddress: destAddr,
                subject: subject,
                body: body,
                replyToMsgId: replyTo?.msgId,
                settings: settings
            )
            let alert = UIAlertController(
                title: NSLocalizedString("Packet Created", comment: ""),
                message: String(
                    format: NSLocalizedString("Saved outbound packet %@. Poll your boss node now to transmit it?", comment: ""),
                    packed.packetURL.lastPathComponent
                ),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: NSLocalizedString("Later", comment: ""), style: .cancel, handler: { [weak self] _ in
                self?.dismiss(animated: true, completion: nil)
            }))
            alert.addAction(UIAlertAction(title: NSLocalizedString("Poll Now", comment: ""), style: .default, handler: { [weak self] _ in
                self?.dismiss(animated: true) {
                    PollManager.shared.startPoll()
                }
            }))
            presentSafely(alert, animated: true)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: NSLocalizedString("Cannot Pack Message", comment: ""), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default, handler: nil))
        presentSafely(alert, animated: true)
    }
}
