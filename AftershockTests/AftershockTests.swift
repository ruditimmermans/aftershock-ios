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
        XCTAssertEqual(AboutViewController.appVersionString, "1.4")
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

}
