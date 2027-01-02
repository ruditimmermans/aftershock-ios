//
//  AftershockTests.swift
//  AftershockTests
//
//  Created by Anatoly Vdovichev on 24/03/2019.
//  Copyright © 2019 ASVCorp. All rights reserved.
//

import UIKit
import XCTest
@testable import Aftershock

class AftershockTests: XCTestCase {

    override func setUp() {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDown() {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testExample() {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
    }

    func testPerformanceExample() {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }

    func testAboutViewControllerAndVersion() {
        XCTAssertEqual(AboutViewController.appVersionString, "2.8")
        XCTAssertEqual(AboutViewController.appDisplayName, "AfterShock IOS")
        XCTAssertEqual(
            AboutViewController.repositoryURLString,
            "https://github.com/ruditimmermans/aftershock-ios"
        )

        let aboutVC = AboutViewController()
        aboutVC.loadViewIfNeeded()

        XCTAssertEqual(aboutVC.displayedAppName, "AfterShock IOS")

        let text = aboutVC.displayedAboutText
        XCTAssertTrue(text.contains("Anatoly Vdovichev"))
        XCTAssertTrue(text.contains("Rudi Timmermans (2:292/140.0)"))
        XCTAssertTrue(text.contains("https://github.com/ruditimmermans/aftershock-ios"))
        XCTAssertTrue(text.contains("GNU General Public License v3.0 (GPLv3)"))
    }

    func testMainOverflowMenuExcludesAbout() {
        let mainVC = MainViewController()
        mainVC.loadViewIfNeeded()

        let sheet = mainVC.makeOverflowMenuController()
        let titles = sheet.actions.compactMap { $0.title }

        XCTAssertFalse(titles.contains(NSLocalizedString("About", comment: "")))
        XCTAssertTrue(titles.contains(NSLocalizedString("Settings", comment: "")))
        XCTAssertTrue(titles.contains(NSLocalizedString("Address Book", comment: "")))
        XCTAssertTrue(titles.contains(NSLocalizedString("Nodelist", comment: "")))
    }

    func testComposeUpdatesNewMessageHeaderWhenRecipientSelectedAndHasNoKeyboardAccessoryBar() throws {
        let defaults = UserDefaults.standard
        let previousHeader = defaults.object(forKey: SettingsHelper.Keys.newMessageHeader)
        let previousSettings = GlobalSettings.instance.settings
        defer {
            if let previousHeader = previousHeader {
                defaults.set(previousHeader, forKey: SettingsHelper.Keys.newMessageHeader)
            } else {
                defaults.removeObject(forKey: SettingsHelper.Keys.newMessageHeader)
            }
            GlobalSettings.instance.settings = previousSettings
        }

        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Belgium"
        settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1")]
        settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854")
        settings.uplinkInetAddress = "boss.example.org"
        settings.newMessageHeader = "Hello %to%!"
        GlobalSettings.instance.settings = settings
        defaults.set("Hello %to%!", forKey: SettingsHelper.Keys.newMessageHeader)

        let composeVC = ComposeMessageViewController(areaTag: MailStorage.netmailTag, replyTo: nil)
        composeVC.loadViewIfNeeded()

        XCTAssertFalse(composeVC.hasKeyboardAccessoryView)
        XCTAssertEqual(composeVC.currentToName, "")
        XCTAssertEqual(composeVC.currentToAddress, "")
        XCTAssertTrue(composeVC.currentBodyText.hasPrefix("Hello !"))

        composeVC.applySelectedRecipient(name: "Rudi Timmermans", address: "2:292/140")
        XCTAssertEqual(composeVC.currentToName, "Rudi Timmermans")
        XCTAssertEqual(composeVC.currentToAddress, "2:292/140")
        XCTAssertTrue(composeVC.currentBodyText.hasPrefix("Hello Rudi Timmermans!"))
        XCTAssertFalse(composeVC.currentBodyText.contains("Hello !"))

        // Selecting another node updates the header again cleanly
        composeVC.applySelectedRecipient(name: "Jane Doe", address: "2:292/854")
        XCTAssertEqual(composeVC.currentToName, "Jane Doe")
        XCTAssertEqual(composeVC.currentToAddress, "2:292/854")
        XCTAssertTrue(composeVC.currentBodyText.hasPrefix("Hello Jane Doe!"))
        XCTAssertFalse(composeVC.currentBodyText.contains("Hello Rudi Timmermans!"))
    }

    func testAddressBookPickerAndForwardedNetmailDoNotAutoPopulateBoss() throws {
        let previousSettings = GlobalSettings.instance.settings
        defer {
            GlobalSettings.instance.settings = previousSettings
        }

        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Belgium"
        settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1")]
        settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854")
        settings.uplinkInetAddress = "boss.example.org"
        GlobalSettings.instance.settings = settings

        // Address Book picker must only show saved entries and never inject a Boss Node section
        let picker = AddressBookViewController(mode: .select(onSelect: { _ in }))
        picker.loadViewIfNeeded()
        picker.viewWillAppear(false)

        XCTAssertEqual(picker.numberOfSections(in: picker.tableView), 1)
        XCTAssertNil(picker.tableView(picker.tableView, titleForHeaderInSection: 0))
        XCTAssertEqual(
            picker.tableView(picker.tableView, numberOfRowsInSection: 0),
            AddressBookStorage.shared.getEntries().count
        )

        // Forwarded Netmail without explicit recipient must also start with empty To / Address fields
        let original = StoredMessage(
            areaTag: MailStorage.duplicateEchomailTag,
            originalAreaTag: "FIDOTEST",
            fromName: "Alice",
            toName: "All",
            fromAddress: "2:292/100",
            toAddress: "2:292/854",
            subject: "Test Forward",
            date: Date(),
            dateString: "29 Dec 26  15:00:00",
            body: "Sample text",
            kludges: [],
            msgId: "2:292/100 12345678",
            replyId: nil
        )
        let forwardVC = ComposeMessageViewController(
            areaTag: MailStorage.netmailTag,
            replyTo: nil,
            forwardMessage: original
        )
        forwardVC.loadViewIfNeeded()
        XCTAssertEqual(forwardVC.currentToName, "")
        XCTAssertEqual(forwardVC.currentToAddress, "")
        XCTAssertTrue(forwardVC.currentBodyText.contains("* Forwarded from area 'FIDOTEST'"))
    }

    func testFromFirstPlaceholderExpansionHelpers() {
        XCTAssertEqual(ComposeMessageViewController.extractFirstName(from: "Rudi Timmermans"), "Rudi")
        XCTAssertEqual(ComposeMessageViewController.extractFirstName(from: "  Jean-Luc   Picard  "), "Jean-Luc")
        XCTAssertEqual(ComposeMessageViewController.extractFirstName(from: "Sysop"), "Sysop")
        XCTAssertEqual(ComposeMessageViewController.extractFirstName(from: "   "), "")

        XCTAssertEqual(
            ComposeMessageViewController.expandNewMessageHeader(
                template: "Hello %fromfirst!",
                recipientName: "Rudi Timmermans"
            ),
            "Hello Rudi!"
        )
        XCTAssertEqual(
            ComposeMessageViewController.expandNewMessageHeader(
                template: "Hello %fromfirst%! (%to%)",
                recipientName: "Rudi Timmermans"
            ),
            "Hello Rudi! (Rudi Timmermans)"
        )
        XCTAssertEqual(
            ComposeMessageViewController.expandNewMessageHeader(
                template: "Hi %FROMFIRST, welcome %tofirst!",
                recipientName: "Jane Doe"
            ),
            "Hi Jane, welcome Jane!"
        )
        XCTAssertEqual(
            ComposeMessageViewController.expandNewMessageHeader(
                template: "50%today for %to",
                recipientName: "Jane Doe"
            ),
            "50%today for Jane Doe"
        )

        XCTAssertEqual(
            ComposeMessageViewController.expandReplyHeader(
                template: "Hello %fromfirst!\nOn %date%, %from% wrote to %tofirst:",
                fromName: "Rudi Timmermans",
                toName: "John Doe",
                dateString: "29 Dec 26  15:00:00"
            ),
            "Hello Rudi!\nOn 29 Dec 26  15:00:00, Rudi Timmermans wrote to John:"
        )
        XCTAssertEqual(
            ComposeMessageViewController.expandReplyHeader(
                template: "Hi %FROMFIRST%!",
                fromName: "Jane Doe",
                toName: "All",
                dateString: "29 Dec 26  15:00:00"
            ),
            "Hi Jane!"
        )
    }

    func testComposeUsesFirstNameOnlyWithFromFirstInNewNetmailEchomailAndReply() {
        let defaults = UserDefaults.standard
        let previousNewHeader = defaults.object(forKey: SettingsHelper.Keys.newMessageHeader)
        let previousReplyHeader = defaults.object(forKey: SettingsHelper.Keys.replyHeader)
        let previousSettings = GlobalSettings.instance.settings
        defer {
            if let previousNewHeader = previousNewHeader {
                defaults.set(previousNewHeader, forKey: SettingsHelper.Keys.newMessageHeader)
            } else {
                defaults.removeObject(forKey: SettingsHelper.Keys.newMessageHeader)
            }
            if let previousReplyHeader = previousReplyHeader {
                defaults.set(previousReplyHeader, forKey: SettingsHelper.Keys.replyHeader)
            } else {
                defaults.removeObject(forKey: SettingsHelper.Keys.replyHeader)
            }
            GlobalSettings.instance.settings = previousSettings
        }

        GlobalSettings.instance.settings = nil
        defaults.set("Hello %fromfirst!", forKey: SettingsHelper.Keys.newMessageHeader)
        defaults.set("Hello %fromfirst!\nOn %date%, %from% wrote:", forKey: SettingsHelper.Keys.replyHeader)

        // New Netmail starts with empty recipient fields and updates header when recipient is chosen
        let netmailVC = ComposeMessageViewController(areaTag: MailStorage.netmailTag, replyTo: nil)
        netmailVC.loadViewIfNeeded()
        XCTAssertEqual(netmailVC.currentToName, "")
        XCTAssertEqual(netmailVC.currentToAddress, "")
        XCTAssertTrue(netmailVC.currentBodyText.hasPrefix("Hello !"))

        netmailVC.applySelectedRecipient(name: "Rudi Timmermans", address: "2:292/140")
        XCTAssertEqual(netmailVC.currentToName, "Rudi Timmermans")
        XCTAssertTrue(netmailVC.currentBodyText.hasPrefix("Hello Rudi!"))
        XCTAssertFalse(netmailVC.currentBodyText.contains("Hello Rudi Timmermans!"))

        // New Echomail
        let echoVC = ComposeMessageViewController(areaTag: "FIDOTEST", replyTo: nil)
        echoVC.loadViewIfNeeded()
        XCTAssertEqual(echoVC.currentToName, "All")
        XCTAssertTrue(echoVC.currentBodyText.hasPrefix("Hello All!"))

        echoVC.applySelectedRecipient(name: "Jane Doe", address: nil)
        XCTAssertEqual(echoVC.currentToName, "Jane Doe")
        XCTAssertTrue(echoVC.currentBodyText.hasPrefix("Hello Jane!"))
        XCTAssertFalse(echoVC.currentBodyText.contains("Hello Jane Doe!"))

        // Reply
        let original = StoredMessage(
            areaTag: "FIDOTEST",
            fromName: "Rudi Timmermans",
            toName: "John Doe",
            fromAddress: "2:292/140",
            toAddress: "2:292/854",
            subject: "Greetings",
            date: Date(),
            dateString: "29 Dec 26  15:00:00",
            body: "Hello there!",
            kludges: [],
            msgId: "2:292/140 12345678",
            replyId: nil
        )
        let replyVC = ComposeMessageViewController(areaTag: "FIDOTEST", replyTo: original)
        replyVC.loadViewIfNeeded()
        XCTAssertEqual(replyVC.currentToName, "Rudi Timmermans")
        XCTAssertTrue(replyVC.currentBodyText.hasPrefix("Hello Rudi!\nOn 29 Dec 26  15:00:00, Rudi Timmermans wrote:"))
    }

    func testComposeDisablesSmartPunctuationAndNormalizesPastedText() {
        let defaults = UserDefaults.standard
        let previousNewHeader = defaults.object(forKey: SettingsHelper.Keys.newMessageHeader)
        let previousSettings = GlobalSettings.instance.settings
        defer {
            if let previousNewHeader = previousNewHeader {
                defaults.set(previousNewHeader, forKey: SettingsHelper.Keys.newMessageHeader)
            } else {
                defaults.removeObject(forKey: SettingsHelper.Keys.newMessageHeader)
            }
            GlobalSettings.instance.settings = previousSettings
        }

        GlobalSettings.instance.settings = nil
        defaults.removeObject(forKey: SettingsHelper.Keys.newMessageHeader)

        let composeVC = ComposeMessageViewController(areaTag: "FIDOTEST", replyTo: nil)
        composeVC.loadViewIfNeeded()

        XCTAssertTrue(composeVC.hasSmartPunctuationDisabled)

        let pastedSubject = "AfterShock\u{2019}s \u{2014} Update\u{2026}"
        composeVC.applySubjectInput(pastedSubject, in: NSRange(location: 0, length: 0))
        XCTAssertEqual(composeVC.currentSubject, "AfterShock's -- Update...")

        let pastedBody = "I\u{2019}ve discussed this \u{2014} using the iOS \u{201C}Shortcuts\u{201D} app, that\u{2019}s what I do\u{2026}\u{00A0}It\u{2019}s smooth\u{200B}!\n"
        composeVC.applyBodyInput(pastedBody, in: NSRange(location: 0, length: 0))

        XCTAssertTrue(composeVC.currentBodyText.hasPrefix("I've discussed this -- using the iOS \"Shortcuts\" app, that's what I do... It's smooth!\n"))
        XCTAssertFalse(composeVC.currentBodyText.contains("\u{2019}"))
        XCTAssertFalse(composeVC.currentBodyText.contains("\u{201C}"))
        XCTAssertFalse(composeVC.currentBodyText.contains("\u{201D}"))
        XCTAssertFalse(composeVC.currentBodyText.contains("\u{2014}"))
        XCTAssertFalse(composeVC.currentBodyText.contains("\u{2026}"))
        XCTAssertFalse(composeVC.currentBodyText.contains("\u{00A0}"))
        XCTAssertFalse(composeVC.currentBodyText.contains("\u{200B}"))
    }

    func testMessageDetailDisplaysWrittenAndReceivedDatesSeparately() {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

        let writtenDate = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 18, minute: 30, second: 0))!
        let arrivedDate = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 9, minute: 15, second: 0))!

        let msgWithArrival = StoredMessage(
            areaTag: "FIDOTEST",
            fromName: "US Sysop",
            toName: "All",
            fromAddress: "1:123/456",
            toAddress: "2:292/854.1",
            subject: "Arrived Today",
            date: writtenDate,
            dateString: "29 Dec 26  13:30:00",
            receivedDate: arrivedDate,
            body: "Hello from USA",
            kludges: ["TZUTC: -0500"],
            msgId: "1:123/456 dddd0004",
            replyId: nil,
            isRead: true
        )

        let detailVC = MessageDetailViewController(message: msgWithArrival)
        detailVC.loadViewIfNeeded()

        XCTAssertEqual(detailVC.currentDisplayedWrittenDateText, AfterShockTheme.formatHeaderDate(writtenDate))
        XCTAssertEqual(detailVC.currentDisplayedReceivedDateText, AfterShockTheme.formatHeaderDate(arrivedDate))
        XCTAssertNotEqual(detailVC.currentDisplayedWrittenDateText, detailVC.currentDisplayedReceivedDateText)

        // Legacy messages without receivedDate fall back to displaying the written date in both rows
        let legacyMsg = StoredMessage(
            areaTag: "FIDOTEST",
            fromName: "Legacy Sysop",
            toName: "All",
            fromAddress: "2:292/854",
            toAddress: "2:292/854.1",
            subject: "Legacy Message",
            date: writtenDate,
            dateString: "29 Dec 26  19:30:00",
            receivedDate: nil,
            body: "Legacy body",
            kludges: [],
            msgId: "2:292/854 dddd0005",
            replyId: nil,
            isRead: true
        )
        let legacyDetailVC = MessageDetailViewController(message: legacyMsg)
        legacyDetailVC.loadViewIfNeeded()
        XCTAssertEqual(legacyDetailVC.currentDisplayedWrittenDateText, AfterShockTheme.formatHeaderDate(writtenDate))
        XCTAssertEqual(legacyDetailVC.currentDisplayedReceivedDateText, AfterShockTheme.formatHeaderDate(writtenDate))
    }

    func testNetmailRecipientLookupCombinesAddressBookAndNodelistWithDeduplicationAndRanking() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AftershockRecipientLookup_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: nil)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let addressBook = AddressBookStorage(
            storageFileURL: tempDir.appendingPathComponent("addressbook.json", isDirectory: false)
        )
        try addressBook.save(AddressBookEntry(
            name: "Rudi Timmermans",
            ftnAddress: "2:292/140",
            systemName: "The Box",
            notes: "Belgium"
        ))
        try addressBook.save(AddressBookEntry(
            name: "AreaFix",
            ftnAddress: "2:292/140",
            systemName: "The Box",
            notes: "Echo robot"
        ))
        try addressBook.save(AddressBookEntry(
            name: "Rudi Point",
            ftnAddress: "2:292/140.1",
            systemName: "AfterShock Point"
        ))

        let sampleNodelist = """
        ;A FidoNet Nodelist Sample
        Zone,2,Europe,Belgium,Zone_Coordinator,-Unpublished-,300,CM
        Host,292,Belgium_Net,Antwerp,Net_Host,-Unpublished-,300,CM
        ,140,The_Box,Antwerp,Rudi_Timmermans,-Unpublished-,300,CM,INA:box.example.org,IBN
        ,200,Ghent_BBS,Ghent,Rudi_Vermeer,-Unpublished-,300,CM,IBN
        Down,201,Old_BBS,Bruges,Rudi_Down,-Unpublished-,300,CM
        ,300,Leuven_BBS,Leuven,Christina_Peeters,-Unpublished-,300,CM,IBN
        ,301,Brussels_BBS,Brussels,John_Smith,-Unpublished-,300,CM,INA:brussels.example.org,IBN
        """
        let nodelist = NodelistManager(
            storageDirectory: tempDir.appendingPathComponent("nodelist", isDirectory: true),
            logger: { _ in }
        )
        try nodelist.importRawNodelist(
            data: Data(sampleNodelist.utf8),
            filename: "nodelist.test",
            sourceURL: "https://nodelist.fidonet.cc/nodelists"
        )

        let lookup = NetmailRecipientLookup(addressBook: addressBook, nodelistManager: nodelist)

        // Empty / whitespace queries produce no results
        XCTAssertTrue(lookup.search(query: "   ").isEmpty)

        // Name query combines Address Book first, then deduplicated Nodelist (active before Down)
        let rudiResult = lookup.search(query: "Rudi")
        XCTAssertEqual(rudiResult.addressBookMatches.map { $0.name }, ["Rudi Point", "Rudi Timmermans"])
        XCTAssertEqual(rudiResult.addressBookMatches.map { $0.source }, [.addressBook, .addressBook])
        XCTAssertEqual(rudiResult.nodelistMatches.map { $0.name }, ["Rudi Vermeer", "Rudi Down"])
        XCTAssertEqual(rudiResult.nodelistMatches.map { $0.address }, ["2:292/200", "2:292/201"])
        XCTAssertEqual(rudiResult.nodelistMatches.map { $0.source }, [.nodelist, .nodelist])
        XCTAssertFalse(rudiResult.nodelistMatches.contains(where: { $0.address == "2:292/140" }))

        // Word-prefix matching finds last name cleanly
        let lastNameResult = lookup.search(query: "Timmer")
        XCTAssertEqual(lastNameResult.addressBookMatches.map { $0.name }, ["Rudi Timmermans"])
        XCTAssertTrue(lastNameResult.nodelistMatches.isEmpty)

        // Searching by address keeps distinct names (e.g. AreaFix and Rudi Timmermans) at the same node
        let addrResult = lookup.search(query: "2:292/140")
        XCTAssertTrue(addrResult.addressBookMatches.contains(where: { $0.name == "AreaFix" && $0.address == "2:292/140" }))
        XCTAssertTrue(addrResult.addressBookMatches.contains(where: { $0.name == "Rudi Timmermans" && $0.address == "2:292/140" }))
        XCTAssertFalse(addrResult.nodelistMatches.contains(where: { $0.name == "Rudi Timmermans" && $0.address == "2:292/140" }))

        // Nodelist flags (like INA:) must not pollute name searches
        let inaResult = lookup.search(query: "Ina")
        XCTAssertEqual(inaResult.nodelistMatches.map { $0.name }, ["Christina Peeters"])

        // Async lookup delivers identical results on the main queue
        let exp = expectation(description: "Async recipient lookup")
        lookup.searchAsync(query: "Rudi") { asyncResult in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(asyncResult, rudiResult)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 3.0)
    }

    func testComposeNetmailAutocompleteShowsAndSelectsFromAddressBookAndNodelist() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AftershockComposeAutocomplete_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: nil)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let defaults = UserDefaults.standard
        let previousNewHeader = defaults.object(forKey: SettingsHelper.Keys.newMessageHeader)
        let previousSettings = GlobalSettings.instance.settings
        defer {
            if let previousNewHeader = previousNewHeader {
                defaults.set(previousNewHeader, forKey: SettingsHelper.Keys.newMessageHeader)
            } else {
                defaults.removeObject(forKey: SettingsHelper.Keys.newMessageHeader)
            }
            GlobalSettings.instance.settings = previousSettings
        }

        GlobalSettings.instance.settings = nil
        defaults.set("Hello %fromfirst!", forKey: SettingsHelper.Keys.newMessageHeader)

        let addressBook = AddressBookStorage(
            storageFileURL: tempDir.appendingPathComponent("addressbook.json", isDirectory: false)
        )
        try addressBook.save(AddressBookEntry(
            name: "Rudi Timmermans",
            ftnAddress: "2:292/140",
            systemName: "The Box"
        ))

        let sampleNodelist = """
        ;A FidoNet Nodelist Sample
        Zone,2,Europe,Belgium,Zone_Coordinator,-Unpublished-,300,CM
        Host,292,Belgium_Net,Antwerp,Net_Host,-Unpublished-,300,CM
        ,140,The_Box,Antwerp,Rudi_Timmermans,-Unpublished-,300,CM,IBN
        ,200,Ghent_BBS,Ghent,Rudi_Vermeer,-Unpublished-,300,CM,IBN
        """
        let nodelist = NodelistManager(
            storageDirectory: tempDir.appendingPathComponent("nodelist", isDirectory: true),
            logger: { _ in }
        )
        try nodelist.importRawNodelist(
            data: Data(sampleNodelist.utf8),
            filename: "nodelist.test",
            sourceURL: "https://nodelist.fidonet.cc/nodelists"
        )

        let netmailVC = ComposeMessageViewController(
            areaTag: MailStorage.netmailTag,
            replyTo: nil,
            addressBook: addressBook,
            nodelistManager: nodelist
        )
        netmailVC.loadViewIfNeeded()

        XCTAssertFalse(netmailVC.hasKeyboardAccessoryView)
        XCTAssertFalse(netmailVC.isShowingRecipientSuggestions)

        // Typing a name shows both Address Book and Nodelist matches in separate sections
        netmailVC.applyToNameInput("Rudi", immediateLookup: true)
        XCTAssertTrue(netmailVC.isShowingRecipientSuggestions)
        XCTAssertEqual(netmailVC.currentRecipientSuggestionSectionTitles, [
            NSLocalizedString("Address Book", comment: ""),
            NSLocalizedString("Nodelist", comment: "")
        ])
        XCTAssertEqual(netmailVC.currentRecipientSuggestions.map { $0.name }, [
            "Rudi Timmermans",
            "Rudi Vermeer"
        ])

        // Selecting a Nodelist suggestion populates To Name, FTN Address, updates header, and hides dropdown
        netmailVC.selectRecipientSuggestion(at: IndexPath(row: 0, section: 1))
        XCTAssertEqual(netmailVC.currentToName, "Rudi Vermeer")
        XCTAssertEqual(netmailVC.currentToAddress, "2:292/200")
        XCTAssertTrue(netmailVC.currentBodyText.hasPrefix("Hello Rudi!"))
        XCTAssertFalse(netmailVC.isShowingRecipientSuggestions)

        // Selecting an Address Book suggestion works equally well
        netmailVC.applyToNameInput("Rudi", immediateLookup: true)
        XCTAssertTrue(netmailVC.isShowingRecipientSuggestions)
        netmailVC.selectRecipientSuggestion(at: IndexPath(row: 0, section: 0))
        XCTAssertEqual(netmailVC.currentToName, "Rudi Timmermans")
        XCTAssertEqual(netmailVC.currentToAddress, "2:292/140")
        XCTAssertFalse(netmailVC.isShowingRecipientSuggestions)

        // Clearing the To Name field hides suggestions
        netmailVC.applyToNameInput("Rudi", immediateLookup: true)
        XCTAssertTrue(netmailVC.isShowingRecipientSuggestions)
        netmailVC.applyToNameInput("", immediateLookup: true)
        XCTAssertFalse(netmailVC.isShowingRecipientSuggestions)

        // Echomail composer does not show Netmail recipient suggestions
        let echoVC = ComposeMessageViewController(
            areaTag: "FIDOTEST",
            replyTo: nil,
            addressBook: addressBook,
            nodelistManager: nodelist
        )
        echoVC.loadViewIfNeeded()
        echoVC.applyToNameInput("Rudi", immediateLookup: true)
        XCTAssertFalse(echoVC.isShowingRecipientSuggestions)
    }

    func testMessageDetailViewControllerEmptyMessagesSafety() {
        let detailVC = MessageDetailViewController(messages: [], initialIndex: 5)
        detailVC.loadViewIfNeeded()
        XCTAssertNil(detailVC.currentDisplayedWrittenDateText)
        XCTAssertNil(detailVC.currentDisplayedReceivedDateText)
    }

    func testComposePlacesCursorDirectlyInToFieldForNewNetmailAndEchomail() {
        func presentAndVerify(_ vc: ComposeMessageViewController, check: () -> Void) {
            let window = UIWindow(frame: UIScreen.main.bounds)
            let nav = AfterShockNavigationController(rootViewController: vc)
            window.rootViewController = nav
            window.makeKeyAndVisible()
            nav.view.layoutIfNeeded()
            vc.loadViewIfNeeded()
            vc.viewWillAppear(false)
            vc.viewDidAppear(false)
            defer {
                vc.view.endEditing(true)
                window.isHidden = true
                window.rootViewController = nil
            }
            check()
        }

        // 1. New Netmail places the cursor directly into the empty 'To' field
        let netmailVC = ComposeMessageViewController(areaTag: MailStorage.netmailTag, replyTo: nil)
        presentAndVerify(netmailVC) {
            XCTAssertTrue(netmailVC.isToNameFirstResponder)
            XCTAssertEqual(netmailVC.currentToName, "")

            // Subsequent appearances (e.g. returning from a picker) must not steal focus back
            netmailVC.view.endEditing(true)
            XCTAssertFalse(netmailVC.isToNameFirstResponder)
            netmailVC.viewDidAppear(false)
            XCTAssertFalse(netmailVC.isToNameFirstResponder)
        }

        // 2. New Echomail places the cursor directly into the 'To' field
        let echoVC = ComposeMessageViewController(areaTag: "FIDOTEST", replyTo: nil)
        presentAndVerify(echoVC) {
            XCTAssertTrue(echoVC.isToNameFirstResponder)
            XCTAssertEqual(echoVC.currentToName, "All")
        }

        // 3. New Netmail opened with a preselected recipient (Address Book / Nodelist) focuses Subject
        let preselected = AddressBookEntry(name: "Rudi Timmermans", ftnAddress: "2:292/140")
        let preselectedVC = ComposeMessageViewController(
            areaTag: MailStorage.netmailTag,
            replyTo: nil,
            initialRecipient: preselected
        )
        presentAndVerify(preselectedVC) {
            XCTAssertFalse(preselectedVC.isToNameFirstResponder)
            XCTAssertTrue(preselectedVC.isSubjectFirstResponder)
        }

        // 4. Reply keeps initial focus out of the 'To' field
        let original = StoredMessage(
            areaTag: "FIDOTEST",
            fromName: "Rudi Timmermans",
            toName: "All",
            fromAddress: "2:292/140",
            toAddress: "2:292/854",
            subject: "Greetings",
            date: Date(),
            dateString: "29 Dec 26  15:00:00",
            body: "Hello!",
            kludges: [],
            msgId: "2:292/140 12345678",
            replyId: nil
        )
        let replyVC = ComposeMessageViewController(areaTag: "FIDOTEST", replyTo: original)
        presentAndVerify(replyVC) {
            XCTAssertFalse(replyVC.isToNameFirstResponder)
        }
    }

    func testSettingsViewControllerHasEnableIPv6Toggle() throws {
        let defaults = UserDefaults.standard
        let previousValue = defaults.object(forKey: SettingsHelper.Keys.enableIPv6)
        let previousSettings = GlobalSettings.instance.settings
        defer {
            if let previousValue = previousValue {
                defaults.set(previousValue, forKey: SettingsHelper.Keys.enableIPv6)
            } else {
                defaults.removeObject(forKey: SettingsHelper.Keys.enableIPv6)
            }
            GlobalSettings.instance.settings = previousSettings
            GlobalSettings.instance.invalidate()
        }

        func findEnableIPv6Cell(in vc: SettingsViewController) -> (IndexPath, UISwitch)? {
            let expectedTitle = NSLocalizedString("Enable IPv6 Connections", comment: "")
            let sections = vc.numberOfSections(in: vc.tableView)
            for section in 0..<sections {
                let rows = vc.tableView(vc.tableView, numberOfRowsInSection: section)
                for row in 0..<rows {
                    let indexPath = IndexPath(row: row, section: section)
                    let cell = vc.tableView(vc.tableView, cellForRowAt: indexPath)
                    if cell.textLabel?.text == expectedTitle, let toggle = cell.accessoryView as? UISwitch {
                        return (indexPath, toggle)
                    }
                }
            }
            return nil
        }

        defaults.removeObject(forKey: SettingsHelper.Keys.enableIPv6)
        GlobalSettings.instance.invalidate()
        XCTAssertTrue(GlobalSettings.instance.currentEnableIPv6)

        let defaultVC = SettingsViewController()
        defaultVC.loadViewIfNeeded()
        let (defaultPath, defaultSwitch) = try XCTUnwrap(findEnableIPv6Cell(in: defaultVC))
        XCTAssertTrue(defaultSwitch.isOn)

        // Toggling the switch must update the SettingsViewController draft state
        defaultSwitch.isOn = false
        defaultSwitch.sendActions(for: .valueChanged)
        let reloadedOffCell = defaultVC.tableView(defaultVC.tableView, cellForRowAt: defaultPath)
        XCTAssertEqual((reloadedOffCell.accessoryView as? UISwitch)?.isOn, false)

        defaults.set(false, forKey: SettingsHelper.Keys.enableIPv6)
        GlobalSettings.instance.invalidate()
        XCTAssertFalse(GlobalSettings.instance.currentEnableIPv6)

        let disabledVC = SettingsViewController()
        disabledVC.loadViewIfNeeded()
        let (_, disabledSwitch) = try XCTUnwrap(findEnableIPv6Cell(in: disabledVC))
        XCTAssertFalse(disabledSwitch.isOn)
    }

    func testSettingsViewControllerHasMailCleanupControls() throws {
        let defaults = UserDefaults.standard
        let previousEcho = defaults.object(forKey: SettingsHelper.Keys.monthlyCleanEchomail)
        let previousNet = defaults.object(forKey: SettingsHelper.Keys.monthlyCleanNetmail)
        let previousSettings = GlobalSettings.instance.settings
        defer {
            if let previousEcho = previousEcho {
                defaults.set(previousEcho, forKey: SettingsHelper.Keys.monthlyCleanEchomail)
            } else {
                defaults.removeObject(forKey: SettingsHelper.Keys.monthlyCleanEchomail)
            }
            if let previousNet = previousNet {
                defaults.set(previousNet, forKey: SettingsHelper.Keys.monthlyCleanNetmail)
            } else {
                defaults.removeObject(forKey: SettingsHelper.Keys.monthlyCleanNetmail)
            }
            GlobalSettings.instance.settings = previousSettings
            GlobalSettings.instance.invalidate()
        }

        func findCell(title: String, in vc: SettingsViewController) -> (IndexPath, UITableViewCell)? {
            let sections = vc.numberOfSections(in: vc.tableView)
            for section in 0..<sections {
                let rows = vc.tableView(vc.tableView, numberOfRowsInSection: section)
                for row in 0..<rows {
                    let indexPath = IndexPath(row: row, section: section)
                    let cell = vc.tableView(vc.tableView, cellForRowAt: indexPath)
                    if cell.textLabel?.text == title {
                        return (indexPath, cell)
                    }
                }
            }
            return nil
        }

        defaults.removeObject(forKey: SettingsHelper.Keys.monthlyCleanEchomail)
        defaults.removeObject(forKey: SettingsHelper.Keys.monthlyCleanNetmail)
        GlobalSettings.instance.invalidate()
        XCTAssertFalse(GlobalSettings.instance.currentMonthlyCleanEchomail)
        XCTAssertFalse(GlobalSettings.instance.currentMonthlyCleanNetmail)

        let vc = SettingsViewController()
        vc.loadViewIfNeeded()

        let echoTitle = NSLocalizedString("Monthly Echomail Cleanup", comment: "")
        let netTitle = NSLocalizedString("Monthly Netmail Cleanup", comment: "")
        let echoNowTitle = NSLocalizedString("Clean Up Echomail Now", comment: "")
        let netNowTitle = NSLocalizedString("Clean Up Netmail Now", comment: "")

        let (echoPath, echoCell) = try XCTUnwrap(findCell(title: echoTitle, in: vc))
        let echoSwitch = try XCTUnwrap(echoCell.accessoryView as? UISwitch)
        XCTAssertFalse(echoSwitch.isOn)

        let (netPath, netCell) = try XCTUnwrap(findCell(title: netTitle, in: vc))
        let netSwitch = try XCTUnwrap(netCell.accessoryView as? UISwitch)
        XCTAssertFalse(netSwitch.isOn)

        XCTAssertNotNil(findCell(title: echoNowTitle, in: vc))
        XCTAssertNotNil(findCell(title: netNowTitle, in: vc))

        // Toggling either switch persists immediately and updates GlobalSettings
        echoSwitch.isOn = true
        echoSwitch.sendActions(for: .valueChanged)
        let reloadedEchoCell = vc.tableView(vc.tableView, cellForRowAt: echoPath)
        XCTAssertEqual((reloadedEchoCell.accessoryView as? UISwitch)?.isOn, true)
        XCTAssertTrue(GlobalSettings.instance.currentMonthlyCleanEchomail)

        netSwitch.isOn = true
        netSwitch.sendActions(for: .valueChanged)
        let reloadedNetCell = vc.tableView(vc.tableView, cellForRowAt: netPath)
        XCTAssertEqual((reloadedNetCell.accessoryView as? UISwitch)?.isOn, true)
        XCTAssertTrue(GlobalSettings.instance.currentMonthlyCleanNetmail)
    }

    func testNavigationBarItemsHaveTitlesAndEllipsisMenusWorkAcrossScreens() throws {
        let now = Date()
        let echoMsg = StoredMessage(
            areaTag: "AFTERSHOCK",
            fromName: "Tolik Vdovichev",
            toName: "Rudi Timmermans",
            fromAddress: "2:385/180",
            toAddress: "2:292/140",
            subject: "Re: Happy new year",
            date: now.addingTimeInterval(-3600),
            dateString: "02 Jan 27  16:13:00",
            receivedDate: now,
            body: "Hello Rudi!",
            kludges: ["TZUTC: 0100"],
            msgId: "2:385/180 6b392247",
            replyId: nil
        )
        let netmailMsg = StoredMessage(
            areaTag: MailStorage.netmailTag,
            fromName: "Boss",
            toName: "Rudi Timmermans",
            fromAddress: "2:292/854",
            toAddress: "2:292/140",
            subject: "Private",
            date: now,
            dateString: "02 Jan 27  17:11:00",
            receivedDate: now,
            body: "Netmail body",
            kludges: [],
            msgId: "2:292/854 11112222",
            replyId: nil
        )
        let dupMsg = StoredMessage(
            areaTag: MailStorage.duplicateEchomailTag,
            originalAreaTag: "FIDOTEST",
            fromName: "Alice",
            toName: "All",
            fromAddress: "2:292/100",
            toAddress: "2:292/854",
            subject: "Dup",
            date: now,
            dateString: "02 Jan 27  17:11:00",
            receivedDate: now,
            body: "Dup body",
            kludges: [],
            msgId: "2:292/100 33334444",
            replyId: nil
        )

        // 1. MessageDetailViewController bar items must all have non-empty titles (for iOS 26 overflow menu)
        let echoDetailVC = MessageDetailViewController(message: echoMsg)
        echoDetailVC.loadViewIfNeeded()

        let rightItems = try XCTUnwrap(echoDetailVC.navigationItem.rightBarButtonItems)
        XCTAssertEqual(rightItems.count, 4)
        for item in rightItems {
            XCTAssertFalse((item.title ?? "").isEmpty, "Bar button item missing title for overflow menu")
            XCTAssertFalse((item.accessibilityLabel ?? "").isEmpty, "Bar button item missing accessibilityLabel")
        }
        XCTAssertEqual(rightItems.map { $0.title ?? "" }, [
            NSLocalizedString("More options", comment: ""),
            NSLocalizedString("Share", comment: ""),
            NSLocalizedString("Forward", comment: ""),
            NSLocalizedString("Reply", comment: "")
        ])

        if #available(iOS 14.0, *) {
            let overflowMenu = try XCTUnwrap(rightItems[0].menu)
            XCTAssertEqual(overflowMenu.children.map { $0.title }, [
                NSLocalizedString("Show Kludges", comment: ""),
                NSLocalizedString("Save Sender", comment: ""),
                NSLocalizedString("Delete", comment: "")
            ])
            let deleteAction = try XCTUnwrap(overflowMenu.children.last as? UIAction)
            XCTAssertTrue(deleteAction.attributes.contains(.destructive))

            let forwardMenu = try XCTUnwrap(rightItems[2].menu)
            XCTAssertEqual(forwardMenu.children.map { $0.title }, [
                NSLocalizedString("Forward", comment: ""),
                NSLocalizedString("Reply Privately via Netmail", comment: ""),
                String(format: NSLocalizedString("Reply in %@", comment: ""), "AFTERSHOCK")
            ])

            let netDetailVC = MessageDetailViewController(message: netmailMsg)
            netDetailVC.loadViewIfNeeded()
            let netForwardMenu = try XCTUnwrap(netDetailVC.navigationItem.rightBarButtonItems?[2].menu)
            XCTAssertEqual(netForwardMenu.children.map { $0.title }, [
                NSLocalizedString("Forward", comment: "")
            ])

            let dupDetailVC = MessageDetailViewController(message: dupMsg)
            dupDetailVC.loadViewIfNeeded()
            let dupForwardMenu = try XCTUnwrap(dupDetailVC.navigationItem.rightBarButtonItems?[2].menu)
            XCTAssertEqual(dupForwardMenu.children.map { $0.title }, [
                NSLocalizedString("Forward", comment: ""),
                NSLocalizedString("Reply Privately via Netmail", comment: ""),
                String(format: NSLocalizedString("Reply in %@", comment: ""), "FIDOTEST")
            ])
        }

        // 2. MessageListViewController, AreasViewController, MainViewController, AddressBookViewController, and ScheduledPollTimesViewController
        let listVCs = [
            MessageListViewController(areaTag: "AFTERSHOCK"),
            MessageListViewController(areaTag: MailStorage.netmailTag),
            MessageListViewController(areaTag: MailStorage.sentNetmailTag),
            MessageListViewController(areaTag: MailStorage.duplicateEchomailTag)
        ]
        for listVC in listVCs {
            listVC.loadViewIfNeeded()
            let items = try XCTUnwrap(listVC.navigationItem.rightBarButtonItems)
            for item in items {
                XCTAssertFalse((item.title ?? "").isEmpty)
                XCTAssertFalse((item.accessibilityLabel ?? "").isEmpty)
            }
            if #available(iOS 14.0, *) {
                XCTAssertNotNil(items.first?.menu)
            }
        }

        let areasVC = AreasViewController()
        areasVC.loadViewIfNeeded()
        let areasOverflow = try XCTUnwrap(areasVC.navigationItem.rightBarButtonItem)
        XCTAssertFalse((areasOverflow.title ?? "").isEmpty)
        if #available(iOS 14.0, *) {
            XCTAssertNotNil(areasOverflow.menu)
        }

        let mainVC = MainViewController()
        mainVC.loadViewIfNeeded()
        let mainItems = try XCTUnwrap(mainVC.navigationItem.rightBarButtonItems)
        for item in mainItems {
            XCTAssertFalse((item.title ?? "").isEmpty)
            XCTAssertFalse((item.accessibilityLabel ?? "").isEmpty)
        }
        if #available(iOS 14.0, *) {
            XCTAssertNotNil(mainItems.first?.menu)
        }

        for abVC in [AddressBookViewController(mode: .manage), AddressBookViewController(mode: .select(onSelect: { _ in }))] {
            abVC.loadViewIfNeeded()
            for item in abVC.navigationItem.rightBarButtonItems ?? [] {
                XCTAssertFalse((item.title ?? "").isEmpty)
            }
        }

        let pollTimesVC = ScheduledPollTimesViewController(times: []) { _ in }
        pollTimesVC.loadViewIfNeeded()
        XCTAssertFalse((pollTimesVC.navigationItem.rightBarButtonItem?.title ?? "").isEmpty)
        XCTAssertFalse((pollTimesVC.navigationItem.rightBarButtonItem?.accessibilityLabel ?? "").isEmpty)
    }

}
