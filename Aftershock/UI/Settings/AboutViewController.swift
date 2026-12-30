//
//  AboutViewController.swift
//  Aftershock
//
//  Displays application version, attribution credits, open-source repository link,
//  and GPLv3 license information.
//

import UIKit

final class AboutViewController: UIViewController {

    static let repositoryURLString = "https://github.com/ruditimmermans/aftershock-ios"
    static let appDisplayName = "AfterShock IOS"
    static let fallbackVersion = "2.0.1"

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let appNameLabel = UILabel()
    private let cardView = UIView()
    private let aboutTextView = UITextView()
    private let repoButton = HoloButton(title: NSLocalizedString("Open GitHub Repository", comment: ""))
    private var lastRenderedFontSize: CGFloat = -1

    static var appVersionString: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = (info?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let shortVersion = shortVersion, !shortVersion.isEmpty {
            return shortVersion
        }
        return fallbackVersion
    }

    var displayedAppName: String {
        return appNameLabel.text ?? ""
    }

    var displayedAboutText: String {
        return aboutTextView.text ?? ""
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = AfterShockTheme.screenBackground

        AfterShockTheme.configureActionBar(
            for: self,
            title: NSLocalizedString("About", comment: ""),
            showBack: true
        )

        setupLayout()
        updateAboutText()
        applyDynamicBorders()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let currentSize = max(14.0, min(20.0, AfterShockTheme.configuredFontSize))
        if currentSize != lastRenderedFontSize {
            updateAboutText()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 13.0, *) {
            if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
                applyDynamicBorders()
                updateAboutText()
            }
        }
    }

    // MARK: - Layout

    private func setupLayout() {
        scrollView.alwaysBounceVertical = true
        scrollView.backgroundColor = AfterShockTheme.screenBackground
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 18
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        // Header block: app icon, app name, and version
        let headerStack = UIStackView()
        headerStack.axis = .vertical
        headerStack.alignment = .center
        headerStack.spacing = 8

        let iconView = UIImageView(image: AfterShockIcons.brandEnvelopeIcon(size: 72))
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 72),
            iconView.heightAnchor.constraint(equalToConstant: 72)
        ])

        appNameLabel.text = AboutViewController.appDisplayName
        appNameLabel.font = UIFont.systemFont(ofSize: 22, weight: .semibold)
        appNameLabel.textColor = AfterShockTheme.primaryText
        appNameLabel.textAlignment = .center

        let versionLabel = UILabel()
        versionLabel.text = String(
            format: NSLocalizedString("Version %@", comment: ""),
            AboutViewController.appVersionString
        )
        versionLabel.font = UIFont.systemFont(ofSize: 15, weight: .regular)
        versionLabel.textColor = AfterShockTheme.secondaryText
        versionLabel.textAlignment = .center

        headerStack.addArrangedSubview(iconView)
        headerStack.addArrangedSubview(appNameLabel)
        headerStack.addArrangedSubview(versionLabel)

        // Credits & license card
        cardView.backgroundColor = AfterShockTheme.groupedCellBackground
        cardView.layer.cornerRadius = 8
        cardView.layer.borderWidth = 1.0
        cardView.translatesAutoresizingMaskIntoConstraints = false

        aboutTextView.backgroundColor = .clear
        aboutTextView.isEditable = false
        aboutTextView.isScrollEnabled = false
        aboutTextView.isSelectable = true
        aboutTextView.textContainerInset = .zero
        aboutTextView.textContainer.lineFragmentPadding = 0
        aboutTextView.dataDetectorTypes = [.link]
        aboutTextView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(aboutTextView)

        NSLayoutConstraint.activate([
            aboutTextView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 16),
            aboutTextView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            aboutTextView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),
            aboutTextView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -16)
        ])

        // Open GitHub button
        repoButton.addTarget(self, action: #selector(openRepositoryTapped), for: .touchUpInside)
        repoButton.translatesAutoresizingMaskIntoConstraints = false
        repoButton.heightAnchor.constraint(equalToConstant: 46).isActive = true

        contentStack.addArrangedSubview(headerStack)
        contentStack.addArrangedSubview(cardView)
        contentStack.addArrangedSubview(repoButton)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: guide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 24),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -24),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -32)
        ])
    }

    private func applyDynamicBorders() {
        cardView.layer.borderColor = AfterShockTheme.fieldBorder.cgColor
    }

    private func updateAboutText() {
        let baseFontSize = max(14.0, min(20.0, AfterShockTheme.configuredFontSize))
        lastRenderedFontSize = baseFontSize
        let bodyFont = UIFont.systemFont(ofSize: baseFontSize, weight: .regular)
        let licenseFont = UIFont.systemFont(ofSize: max(13.0, baseFontSize - 1.0), weight: .medium)

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 4
        paragraphStyle.paragraphSpacing = 12

        let creditsText = NSLocalizedString(
            "Thanks to Anatoly Vdovichev for initiating the AfterShock repository for iOS. The AfterShock app for iOS has now been updated to a functional version by Rudi Timmermans (2:292/140.0). It remains open-source, and the repository can be found here: https://github.com/ruditimmermans/aftershock-ios",
            comment: ""
        )
        let licenseText = NSLocalizedString(
            "Distributed under the terms of the GNU General Public License v3.0 (GPLv3).",
            comment: ""
        )

        let attributed = NSMutableAttributedString(
            string: creditsText,
            attributes: [
                .font: bodyFont,
                .foregroundColor: AfterShockTheme.primaryText,
                .paragraphStyle: paragraphStyle
            ]
        )

        let urlRange = (creditsText as NSString).range(of: AboutViewController.repositoryURLString)
        if urlRange.location != NSNotFound, let url = URL(string: AboutViewController.repositoryURLString) {
            attributed.addAttribute(.link, value: url, range: urlRange)
        }

        let licenseParagraph = NSMutableParagraphStyle()
        licenseParagraph.lineSpacing = 4

        attributed.append(NSAttributedString(string: "\n\n"))
        attributed.append(NSAttributedString(
            string: licenseText,
            attributes: [
                .font: licenseFont,
                .foregroundColor: AfterShockTheme.secondaryText,
                .paragraphStyle: licenseParagraph
            ]
        ))

        aboutTextView.attributedText = attributed
        aboutTextView.linkTextAttributes = [
            .foregroundColor: AfterShockTheme.accentBlue,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
    }

    // MARK: - Actions

    @objc private func openRepositoryTapped() {
        guard let url = URL(string: AboutViewController.repositoryURLString) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}
