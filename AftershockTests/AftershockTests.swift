//
//  AftershockTests.swift
//  AftershockTests
//
//  Created by Anatoly Vdovichev on 24/03/2019.
//  Copyright © 2019 ASVCorp. All rights reserved.
//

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
        XCTAssertEqual(AboutViewController.appVersionString, "1.6")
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

    func testComposeUpdatesNewMessageHeaderWhenRecipientSelectedAndHasNoKeyboardAccessoryBar() {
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

        GlobalSettings.instance.settings = nil
        defaults.set("Hello %to%!", forKey: SettingsHelper.Keys.newMessageHeader)

        let composeVC = ComposeMessageViewController(areaTag: MailStorage.netmailTag, replyTo: nil)
        composeVC.loadViewIfNeeded()

        XCTAssertFalse(composeVC.hasKeyboardAccessoryView)
        XCTAssertEqual(composeVC.currentToName, "Sysop")
        XCTAssertTrue(composeVC.currentBodyText.hasPrefix("Hello Sysop!"))

        composeVC.applySelectedRecipient(name: "Rudi Timmermans", address: "2:292/140")
        XCTAssertEqual(composeVC.currentToName, "Rudi Timmermans")
        XCTAssertEqual(composeVC.currentToAddress, "2:292/140")
        XCTAssertTrue(composeVC.currentBodyText.hasPrefix("Hello Rudi Timmermans!"))
        XCTAssertFalse(composeVC.currentBodyText.contains("Hello Sysop!"))

        // Selecting another node updates the header again cleanly
        composeVC.applySelectedRecipient(name: "Jane Doe", address: "2:292/854")
        XCTAssertEqual(composeVC.currentToName, "Jane Doe")
        XCTAssertEqual(composeVC.currentToAddress, "2:292/854")
        XCTAssertTrue(composeVC.currentBodyText.hasPrefix("Hello Jane Doe!"))
        XCTAssertFalse(composeVC.currentBodyText.contains("Hello Rudi Timmermans!"))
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

        // New Netmail
        let netmailVC = ComposeMessageViewController(areaTag: MailStorage.netmailTag, replyTo: nil)
        netmailVC.loadViewIfNeeded()
        XCTAssertTrue(netmailVC.currentBodyText.hasPrefix("Hello Sysop!"))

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

}
