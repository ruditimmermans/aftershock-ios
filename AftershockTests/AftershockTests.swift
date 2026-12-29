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
        XCTAssertEqual(AboutViewController.appVersionString, "1.3")
        XCTAssertEqual(
            AboutViewController.repositoryURLString,
            "https://github.com/ruditimmermans/aftershock-ios"
        )

        let aboutVC = AboutViewController()
        aboutVC.loadViewIfNeeded()

        let text = aboutVC.displayedAboutText
        XCTAssertTrue(text.contains("Anatoly Vdovichev"))
        XCTAssertTrue(text.contains("Rudi Timmermans (2:292/140.0)"))
        XCTAssertTrue(text.contains("https://github.com/ruditimmermans/aftershock-ios"))
        XCTAssertTrue(text.contains("GNU General Public License v3.0 (GPLv3)"))
    }

}
