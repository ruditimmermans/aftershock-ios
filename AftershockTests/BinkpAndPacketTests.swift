//
//  BinkpAndPacketTests.swift
//  AftershockTests
//
//  Unit tests for Binkp protocol client, CRAM-MD5/CRC-32 crypto, FidoNet Type 2+ .PKT
//  parsing/serialization, ZIP ARCmail bundle extraction, PacketProcessor, and SettingsHelper.
//

import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import Aftershock

private final class MockBinkpTransport: BinkpTransport {
    var writtenFrames: [BinkpFrame] = []
    private var incomingQueue: [BinkpFrame] = []
    private var onWrite: ((BinkpFrame, MockBinkpTransport) -> Void)?
    private var hasReadableDataHandler: ((Int32) throws -> Bool)?
    var connectedHost: String?
    var connectedPort: Int?
    var isClosed = false

    init(
        initialIncoming: [BinkpFrame] = [],
        onWrite: ((BinkpFrame, MockBinkpTransport) -> Void)? = nil,
        hasReadableDataHandler: ((Int32) throws -> Bool)? = nil
    ) {
        self.incomingQueue = initialIncoming
        self.onWrite = onWrite
        self.hasReadableDataHandler = hasReadableDataHandler
    }

    func enqueueIncoming(_ frames: [BinkpFrame]) {
        incomingQueue.append(contentsOf: frames)
    }

    func connect(host: String, port: Int, timeout: TimeInterval) throws {
        connectedHost = host
        connectedPort = port
    }

    func writeFrame(_ frame: BinkpFrame, timeout: TimeInterval) throws {
        writtenFrames.append(frame)
        onWrite?(frame, self)
    }

    func readFrame(timeout: TimeInterval) throws -> BinkpFrame {
        guard !incomingQueue.isEmpty else {
            throw BinkpTransportError.connectionClosed
        }
        return incomingQueue.removeFirst()
    }

    func hasReadableData(timeoutMs: Int32) throws -> Bool {
        if let handler = hasReadableDataHandler {
            return try handler(timeoutMs)
        }
        return !incomingQueue.isEmpty
    }

    func close() {
        isClosed = true
    }

    func cancel() {
        isClosed = true
    }
}

class BinkpAndPacketTests: XCTestCase {

    private var tempRoot: URL!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AftershockTests_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true, attributes: nil)
    }

    override func tearDown() {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
        super.tearDown()
    }

    // MARK: - Crypto & CRAM-MD5 Tests

    func testMD5TestVectors() {
        XCTAssertEqual(FidoCrypto.encodeHex(FidoCrypto.md5(Data())), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(FidoCrypto.encodeHex(FidoCrypto.md5(Data("abc".utf8))), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(FidoCrypto.encodeHex(FidoCrypto.md5(Data("message digest".utf8))), "f96b697d7cb7938d525a2f31aaf161d0")
    }

    func testHMACMD5AndBinkpCramMD5() {
        // RFC 2104 / RFC 2202 test vector #2: key = "Jefe", data = "what do ya want for nothing?"
        let key = Data("Jefe".utf8)
        let msg = Data("what do ya want for nothing?".utf8)
        let digest = FidoCrypto.encodeHex(FidoCrypto.hmacMD5(key: key, message: msg))
        XCTAssertEqual(digest, "750c783e6ab0b503eaa86e310a5db738")

        let challengeHex = FidoCrypto.encodeHex(msg)
        let cram = FidoCrypto.binkpCramMD5Response(challengeHex: challengeHex, password: "Jefe")
        XCTAssertEqual(cram, "CRAM-MD5-750c783e6ab0b503eaa86e310a5db738")
    }

    func testCRC32TestVector() {
        let crc = FidoCrypto.crc32(Data("123456789".utf8))
        XCTAssertEqual(crc, 0xCBF43926)
    }

    // MARK: - Codepage Tests

    func testCP866AndRussianNReplacement() {
        let text = "Привет, НОВЫЙ мир!"
        let encodedExact = FidoCodepage.cp866.encode(text, replaceRussianN: false)
        XCTAssertEqual(FidoCodepage.cp866.decode(encodedExact), text)

        let encodedSafe = FidoCodepage.cp866.encode(text, replaceRussianN: true)
        XCTAssertFalse(encodedSafe.contains(0x8D), "Soft-CR byte 0x8D must be replaced with Latin H when replaceRussianN is true")
        XCTAssertEqual(FidoCodepage.cp866.decode(encodedSafe), "Привет, HОВЫЙ мир!")
    }

    func testCHRSKludgeParsing() {
        XCTAssertEqual(FidoCodepage.fromCHRS("CP866 2"), .cp866)
        XCTAssertEqual(FidoCodepage.fromCHRS("IBMPC 2"), .cp866)
        XCTAssertEqual(FidoCodepage.fromCHRS("CP437 2"), .cp437)
        XCTAssertEqual(FidoCodepage.fromCHRS("CP858 2"), .cp858)
        XCTAssertEqual(FidoCodepage.fromCHRS("IBM858 2"), .cp858)
        XCTAssertEqual(FidoCodepage.fromCHRS("CP1252 2"), .cp1252)
        XCTAssertEqual(FidoCodepage.fromCHRS("WINDOWS-1252 2"), .cp1252)
        XCTAssertEqual(FidoCodepage.fromCHRS("UTF-8 4"), .utf8)
        XCTAssertEqual(FidoCodepage.fromCHRS("UTF_8 4"), .utf8)
        XCTAssertEqual(FidoCodepage.fromCHRS("LATIN-1 2"), .latin1)
        XCTAssertEqual(FidoCodepage.fromCHRS("LATIN-9 2"), .latin9)
        XCTAssertEqual(FidoCodepage.fromCHRS("ISO-8859-15 2"), .latin9)
    }

    func testEuroSymbolSupportAcrossCodepagesAndPackets() throws {
        // Native single-byte and UTF-8 Euro encoding & decoding
        let cp858Bytes = FidoCodepage.cp858.encode("\u{20AC}99")
        XCTAssertEqual(cp858Bytes, Data([0xD5, 0x39, 0x39]))
        XCTAssertEqual(FidoCodepage.cp858.decode(cp858Bytes), "\u{20AC}99")

        let cp1252Bytes = FidoCodepage.cp1252.encode("\u{20AC}99")
        XCTAssertEqual(cp1252Bytes, Data([0x80, 0x39, 0x39]))
        XCTAssertEqual(FidoCodepage.cp1252.decode(cp1252Bytes), "\u{20AC}99")

        let latin9Bytes = FidoCodepage.latin9.encode("\u{20AC}99")
        XCTAssertEqual(latin9Bytes, Data([0xA4, 0x39, 0x39]))
        XCTAssertEqual(FidoCodepage.latin9.decode(latin9Bytes), "\u{20AC}99")

        let utf8Bytes = FidoCodepage.utf8.encode("\u{20AC}99")
        XCTAssertEqual(utf8Bytes, Data([0xE2, 0x82, 0xAC, 0x39, 0x39]))
        XCTAssertEqual(FidoCodepage.utf8.decode(utf8Bytes), "\u{20AC}99")

        // Inbound LATIN-1 with Windows-1252 byte 0x80 decodes € cleanly (WHATWG standard),
        // while outbound LATIN-1 / CP437 / CP850 fall back to ASCII "EUR".
        XCTAssertEqual(FidoCodepage.latin1.decode(Data([0x80, 0x39, 0x39])), "\u{20AC}99")
        XCTAssertEqual(FidoCodepage.cp437.decode(FidoCodepage.cp437.encode("\u{20AC}99")), "EUR99")
        XCTAssertEqual(FidoCodepage.cp850.decode(FidoCodepage.cp850.encode("\u{20AC}99")), "EUR99")
        XCTAssertEqual(FidoCodepage.latin1.decode(FidoCodepage.latin1.encode("\u{20AC}99")), "EUR99")

        // Resilient UTF-8 decoding: a stray CP437 byte or soft-CR (0x8D) inside a UTF-8 message
        // must NOT cause the entire message to fall back to CP437 (which mangles €99 into Γé¼99).
        var mixedUTF8 = Data("Price: ".utf8)
        mixedUTF8.append(contentsOf: [0xE2, 0x82, 0xAC, 0x39, 0x39]) // UTF-8 "€99"
        mixedUTF8.append(contentsOf: [0x20, 0x8D, 0x63, 0x61, 0x66, 0x82]) // soft-CR + CP437 "café"
        XCTAssertEqual(FidoCodepage.utf8.decode(mixedUTF8), "Price: \u{20AC}99 café")

        // Outbound Echomail packing round-trip across Euro-capable and fallback codepages
        let storage = MailStorage(rootDirectory: tempRoot)
        let processor = PacketProcessor(storage: storage, logger: { _ in })

        let expectedByCodepage: [(setting: String, expectedCharset: FidoCodepage, expectedText: String)] = [
            ("UTF-8", .utf8, "\u{20AC}99"),
            ("CP858", .cp858, "\u{20AC}99"),
            ("CP1252", .cp1252, "\u{20AC}99"),
            ("LATIN-9", .latin9, "\u{20AC}99"),
            ("CP437", .cp437, "EUR99"),
            ("CP850", .cp850, "EUR99")
        ]

        for entry in expectedByCodepage {
            let settings = InstanceSettings()
            settings.sysopName = "Rudi Timmermans"
            settings.stationName = "AfterShock Point"
            settings.location = "Belgium"
            settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1")]
            settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854")
            settings.uplinkInetAddress = "boss.example.org"
            settings.uplinkInetPort = 24554
            settings.codepage = entry.setting

            let packed = try processor.composeAndPackMessage(
                areaTag: "FIDOTEST",
                toName: "All",
                destAddress: nil,
                subject: "Price \u{20AC}99",
                body: "Special offer: \u{20AC}99 in Belgi\u{00EB}!",
                settings: settings
            )

            let rawPkt = try Data(contentsOf: packed.packetURL)
            let parsed = try FidoPacket.parse(data: rawPkt, defaultCodepage: .cp437)
            XCTAssertEqual(parsed.messages.count, 1)
            XCTAssertEqual(parsed.messages[0].charset, entry.expectedCharset)
            XCTAssertEqual(parsed.messages[0].subject, "Price \(entry.expectedText)")
            XCTAssertTrue(parsed.messages[0].body.contains("Special offer: \(entry.expectedText) in Belgi\u{00EB}!"))
        }

        // Untagged inbound UTF-8 echomail (no CHRS kludge) containing €99 must auto-detect UTF-8
        let orig = try FTNAddress(address: "2:292/854")
        let dest = try FTNAddress(address: "2:292/854.1")
        let utf8Msg = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            toName: "All",
            fromName: "Remote Sysop",
            subject: "Offer \u{20AC}99",
            areaTag: "FIDOTEST",
            body: "Only \u{20AC}99 today!",
            msgId: "2:292/854 1234abcd",
            charset: .utf8
        )
        let taggedPkt = FidoPacket(header: FidoPacketHeader(origAddress: orig, destAddress: dest), messages: [utf8Msg]).serialize(codepage: .utf8)
        let chrsTag = Data("\u{01}CHRS: UTF-8 4\r".utf8)
        let chrsRange = try XCTUnwrap(taggedPkt.range(of: chrsTag))
        var untaggedPkt = Data()
        untaggedPkt.append(taggedPkt[..<chrsRange.lowerBound])
        untaggedPkt.append(taggedPkt[chrsRange.upperBound...])

        let parsedUntagged = try FidoPacket.parse(data: untaggedPkt, defaultCodepage: .cp437)
        XCTAssertEqual(parsedUntagged.messages.first?.charset, .utf8)
        XCTAssertEqual(parsedUntagged.messages.first?.subject, "Offer \u{20AC}99")
        XCTAssertTrue(parsedUntagged.messages.first?.body.contains("Only \u{20AC}99 today!") == true)

        // Verify untagged CP437 and CP866 bytes are NOT falsely classified as UTF-8
        XCTAssertFalse(FidoCodepage.looksLikeUTF8([FidoCodepage.cp437.encode("België café")]))
        XCTAssertFalse(FidoCodepage.looksLikeUTF8([FidoCodepage.cp866.encode("Привет, мир!")]))
        XCTAssertFalse(FidoCodepage.looksLikeUTF8([FidoCodepage.cp866.encode("раб")]))
        XCTAssertTrue(FidoCodepage.looksLikeUTF8([Data("\u{20AC}99".utf8)]))
    }

    func testTypographicNormalizationCodepageFallbacksAndCRLFDetection() throws {
        // Smart quotes, dashes, ellipsis, NBSP, zero-width space, soft hyphen, line separator, and NFD accents
        let pasted = "I\u{2019}ve discussed this \u{2014} if I\u{2019}m not mistaken\u{2026} It\u{2019}s \u{201C}Shortcuts\u{201D}\u{00A0}that\u{2019}s\u{200B} smooth\u{00AD}!\u{2028}Belgie\u{0308}, cafe\u{0301}, \u{2013} Привет!"
        let normalized = FidoCodepage.normalizeForFidoNet(pasted)
        XCTAssertEqual(
            normalized,
            "I've discussed this -- if I'm not mistaken... It's \"Shortcuts\" that's smooth!\nBelgië, café, - Привет!"
        )

        // Single-byte CP437 encoding must preserve native accents and gracefully fall back unmapped punctuation
        let cp437Encoded = FidoCodepage.cp437.encode("I\u{2019}ve got \u{20AC}5 at cafe\u{0301} \u{2014} \u{201C}Belgie\u{0308}\u{201D}\u{2026}")
        XCTAssertEqual(
            FidoCodepage.cp437.decode(cp437Encoded),
            "I've got EUR5 at café -- \"België\"..."
        )

        // Outbound Echomail packing with both UTF-8 and CP437 settings must never emit UTF-8 curly apostrophe bytes (E2 80 99)
        let storage = MailStorage(rootDirectory: tempRoot)
        let processor = PacketProcessor(storage: storage, logger: { _ in })

        for configuredCodepage in ["UTF-8", "CP437"] {
            let settings = InstanceSettings()
            settings.sysopName = "Rudi Timmermans"
            settings.stationName = "AfterShock Point"
            settings.location = "Belgium"
            settings.origin = "Rudi\u{2019}s Point"
            settings.tearline = "AfterShock\u{2019}s iOS"
            settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1")]
            settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854")
            settings.uplinkInetAddress = "boss.example.org"
            settings.uplinkInetPort = 24554
            settings.codepage = configuredCodepage

            let rawBody = "I\u{2019}ve discussed this. If I\u{2019}m not mistaken, it\u{2019}s all come together \u{2014} that\u{2019}s great!"
            let packed = try processor.composeAndPackMessage(
                areaTag: "FIDOTEST",
                toName: "All",
                destAddress: nil,
                subject: "AfterShock\u{2019}s Update",
                body: rawBody,
                settings: settings
            )

            let expectedBodyText = "I've discussed this. If I'm not mistaken, it's all come together -- that's great!"
            XCTAssertTrue(packed.storedMessage.body.contains(expectedBodyText))
            XCTAssertEqual(packed.storedMessage.subject, "AfterShock's Update")

            let rawPkt = try Data(contentsOf: packed.packetURL)
            // Must not contain the UTF-8 sequence for U+2019 (0xE2 0x80 0x99) that CP437 readers mangle as ΓÇÖ / CÇÖ
            let curlyQuoteUTF8 = Data([0xE2, 0x80, 0x99])
            XCTAssertNil(rawPkt.range(of: curlyQuoteUTF8))

            // Even if a legacy CP437 reader parses the packet ignoring CHRS: UTF-8 4, the ASCII text stays clean
            let parsed = try FidoPacket.parse(data: rawPkt, defaultCodepage: .cp437)
            XCTAssertEqual(parsed.messages.count, 1)
            XCTAssertEqual(parsed.messages[0].subject, "AfterShock's Update")
            XCTAssertTrue(parsed.messages[0].body.contains(expectedBodyText))
            XCTAssertEqual(parsed.messages[0].tearline, "--- AfterShock's iOS")
            XCTAssertEqual(parsed.messages[0].originLine, " * Origin: Rudi's Point (2:292/854.1)")
        }

        // Inbound packets with CRLF kludge line endings must still detect CHRS: UTF-8 4
        let orig = try FTNAddress(address: "2:292/854")
        let dest = try FTNAddress(address: "2:292/854.1")
        let utf8Msg = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            toName: "All",
            fromName: "Remote Sysop",
            subject: "CRLF UTF-8",
            areaTag: "FIDOTEST",
            body: "Belgi\u{00EB} \u{2019} café",
            msgId: "2:292/854 99887766",
            charset: .utf8
        )
        let crPacket = FidoPacket(header: FidoPacketHeader(origAddress: orig, destAddress: dest), messages: [utf8Msg]).serialize(codepage: .utf8)
        // Rewrite body CR (0x0D) delimiters into CRLF (0x0D 0x0A) after the 58-byte packet header and 34-byte message header
        var crlfPacket = Data(crPacket.prefix(58 + 34))
        for byte in crPacket.dropFirst(58 + 34) {
            crlfPacket.append(byte)
            if byte == 0x0D {
                crlfPacket.append(0x0A)
            }
        }
        let parsedCRLF = try FidoPacket.parse(data: crlfPacket, defaultCodepage: .cp437)
        XCTAssertEqual(parsedCRLF.messages.first?.charset, .utf8)
        XCTAssertTrue(parsedCRLF.messages.first?.body.contains("België ’ café") == true)
    }

    // MARK: - FidoPacket Type 2+ Round-Trip Tests

    func testType2PlusPacketSerializeAndParseRoundTrip() throws {
        let orig = try FTNAddress(address: "2:292/854.1@fidonet")
        let boss = try FTNAddress(address: "2:292/854@fidonet")
        let dest = try FTNAddress(address: "2:5020/1042.42@fidonet")

        let netmail = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            attributes: [.private, .local],
            toName: "Sysop",
            fromName: "Rudi Timmermans",
            subject: "Hello Netmail",
            areaTag: nil,
            body: "Testing FTS-0001 Netmail routing.",
            kludges: ["MSGID: 2:292/854.1 12345678", "PID: AfterShock/iOS 1.0"],
            msgId: "2:292/854.1 12345678",
            charset: .cp437,
            tearline: "--- AfterShock/iOS"
        )

        let echomail = FidoPackedMessage(
            origAddress: orig,
            destAddress: boss,
            attributes: [.local],
            toName: "All",
            fromName: "Rudi Timmermans",
            subject: "Echo Test",
            areaTag: "FIDOTEST",
            body: "Hello from iOS!",
            kludges: ["MSGID: 2:292/854.1 12345679"],
            msgId: "2:292/854.1 12345679",
            charset: .utf8,
            originLine: " * Origin: AfterShock Point (2:292/854.1)",
            tearline: "--- AfterShock/iOS"
        )

        let header = FidoPacketHeader(origAddress: orig, destAddress: boss, password: "SECRETPW")
        let packet = FidoPacket(header: header, messages: [netmail, echomail])
        let raw = packet.serialize(codepage: .cp437)

        let parsed = try FidoPacket.parse(data: raw, defaultCodepage: .cp437)
        XCTAssertTrue(parsed.header.isType2Plus)
        XCTAssertEqual(parsed.header.origAddress.string4D, "2:292/854.1")
        XCTAssertEqual(parsed.header.destAddress.string4D, "2:292/854")
        XCTAssertEqual(parsed.header.password, "SECRETPW")
        XCTAssertEqual(parsed.messages.count, 2)

        let parsedNet = parsed.messages[0]
        XCTAssertTrue(parsedNet.isNetmail)
        XCTAssertEqual(parsedNet.origAddress.string4D, "2:292/854.1")
        XCTAssertEqual(parsedNet.destAddress.string4D, "2:5020/1042.42")
        XCTAssertEqual(parsedNet.subject, "Hello Netmail")
        XCTAssertTrue(parsedNet.body.contains("Testing FTS-0001 Netmail routing."))

        let parsedEcho = parsed.messages[1]
        XCTAssertFalse(parsedEcho.isNetmail)
        XCTAssertEqual(parsedEcho.normalizedAreaTag, "FIDOTEST")
        XCTAssertEqual(parsedEcho.msgId, "2:292/854.1 12345679")
        XCTAssertTrue(parsedEcho.body.contains("Hello from iOS!"))
    }

    // MARK: - ZIP Bundle & PacketProcessor Tests

    func testZipBundleTossingAndDeduplication() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        let processor = PacketProcessor(storage: storage, logger: { _ in })

        let orig = try FTNAddress(address: "2:292/854")
        let dest = try FTNAddress(address: "2:292/854.1")
        let msg = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            toName: "All",
            fromName: "Boss Sysop",
            subject: "Welcome to FidoNet",
            areaTag: "BENELUX.SYSOP",
            body: "Welcome aboard!",
            msgId: "2:292/854 aabbccdd",
            charset: .cp437
        )
        let pktData = FidoPacket(header: FidoPacketHeader(origAddress: orig, destAddress: dest), messages: [msg]).serialize()
        let zipData = ZipBundleExtractor.createStoredZip(entries: [ZipBundleEntry(filename: "aabbccdd.pkt", data: pktData)])

        XCTAssertTrue(ZipBundleExtractor.isZipData(zipData))
        XCTAssertTrue(ZipBundleExtractor.isBundleFilename("0000fffe.mo0"))

        _ = try storage.saveInboundFile(data: zipData, filename: "0000fffe.mo0")
        let firstRun = processor.processInboundDirectory(settings: nil)
        XCTAssertEqual(firstRun.bundlesUnpacked, 1)
        XCTAssertEqual(firstRun.packetsProcessed, 1)
        XCTAssertEqual(firstRun.messagesTossed, 1)
        XCTAssertEqual(firstRun.duplicatesSkipped, 0)

        let messages = storage.getMessages(inArea: "BENELUX.SYSOP")
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages.first?.subject, "Welcome to FidoNet")
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.duplicateEchomailTag).count, 0)

        // Toss the exact same bundle again: duplicate echo-mail must be moved to DUPLICATES folder
        _ = try storage.saveInboundFile(data: zipData, filename: "0000fffe.mo1")
        let secondRun = processor.processInboundDirectory(settings: nil)
        XCTAssertEqual(secondRun.messagesTossed, 0)
        XCTAssertEqual(secondRun.duplicatesSkipped, 1)
        XCTAssertEqual(storage.getMessages(inArea: "BENELUX.SYSOP").count, 1)

        let duplicates = storage.getMessages(inArea: MailStorage.duplicateEchomailTag)
        XCTAssertEqual(duplicates.count, 1)
        XCTAssertEqual(duplicates.first?.areaTag, MailStorage.duplicateEchomailTag)
        XCTAssertEqual(duplicates.first?.originalAreaTag, "BENELUX.SYSOP")
        XCTAssertEqual(duplicates.first?.subject, "Welcome to FidoNet")
        XCTAssertEqual(storage.totalUnreadCounts().echoes, 1)
    }

    // MARK: - Binkp Client Full Session Test (CRAM-MD5 + Upload + Download)

    func testBinkpClientPollWithCramMD5AndFileExchange() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Belgium"
        settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1@fidonet")]
        settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854@fidonet")
        settings.uplinkInetAddress = "boss.example.org"
        settings.uplinkInetPort = 24554
        settings.uplinkPassword = "bosssecret"
        settings.useCramMD5 = true
        settings.connectionTimeout = 10

        // Stage one outbound packet
        let outboundPayload = Data("OUTBOUND-PKT-CONTENT".utf8)
        _ = try storage.writeOutboundFile(data: outboundPayload, filename: "11223344.pkt")

        // Prepare one inbound packet from boss
        let inboundMsg = FidoPackedMessage(
            origAddress: settings.uplinkFtnAddress,
            destAddress: settings.ftnAddresses[0],
            toName: "Rudi Timmermans",
            fromName: "Boss",
            subject: "Inbound via Binkp",
            areaTag: nil,
            body: "Delivered by mock binkd!",
            msgId: "2:292/854 deadbeef"
        )
        let inboundPkt = FidoPacket(
            header: FidoPacketHeader(origAddress: settings.uplinkFtnAddress, destAddress: settings.ftnAddresses[0]),
            messages: [inboundMsg]
        ).serialize()

        let challengeHex = "0102030405060708090a0b0c0d0e0f10"
        let expectedCram = FidoCrypto.binkpCramMD5Response(challengeHex: challengeHex, password: "bosssecret")!

        var receivedOutboundBytes = Data()
        var currentOutboundInfo: BinkpFileInfo?

        let mockTransport = MockBinkpTransport(
            initialIncoming: [
                .command(.mNul, "SYS Mock Boss BBS"),
                .command(.mNul, "ZYZ Boss Sysop"),
                .command(.mNul, "LOC Brussels"),
                .command(.mNul, "VER binkd/1.1a-115/Linux binkp/1.1"),
                .command(.mNul, "OPT CRAM-MD5-\(challengeHex)"),
                .command(.mAdr, "2:292/854@fidonet")
            ],
            onWrite: { frame, transport in
                switch frame {
                case .command(.mPwd, let pwd):
                    if pwd == expectedCram {
                        transport.enqueueIncoming([
                            .command(.mOk, "secure"),
                            .command(.mFile, "deadbeef.pkt \(inboundPkt.count) 1700000000 0"),
                            .data(inboundPkt),
                            .command(.mEob, "")
                        ])
                    } else {
                        transport.enqueueIncoming([.command(.mErr, "Bad password")])
                    }
                case .command(.mFile, let args):
                    currentOutboundInfo = BinkpFileInfo.parse(args)
                    receivedOutboundBytes = Data()
                case .data(let chunk):
                    receivedOutboundBytes.append(chunk)
                    if let info = currentOutboundInfo, Int64(receivedOutboundBytes.count) >= info.size {
                        transport.enqueueIncoming([.command(.mGot, info.formatArgument(includeOffset: false))])
                        currentOutboundInfo = nil
                    }
                default:
                    break
                }
            }
        )

        let client = BinkpClient(settings: settings, storage: storage, transport: mockTransport, logger: { _ in })
        let result = try client.poll()

        XCTAssertEqual(mockTransport.connectedHost, "boss.example.org")
        XCTAssertEqual(mockTransport.connectedPort, 24554)
        XCTAssertTrue(result.usedCramMD5)
        XCTAssertTrue(result.isSecure)
        XCTAssertEqual(result.remoteSystemName, "Mock Boss BBS")
        XCTAssertEqual(result.sentFiles, ["11223344.pkt"])
        XCTAssertEqual(receivedOutboundBytes, outboundPayload)
        XCTAssertEqual(storage.outboundCount(), 0, "Outbound packet must be removed after M_GOT")
        XCTAssertEqual(result.receivedFiles.count, 1)

        // Toss received inbound packet and verify it lands in NETMAIL
        let processor = PacketProcessor(storage: storage, logger: { _ in })
        let summary = processor.processInboundDirectory(settings: settings)
        XCTAssertEqual(summary.messagesTossed, 1)
        let netmail = storage.getMessages(inArea: "NETMAIL")
        XCTAssertEqual(netmail.count, 1)
        XCTAssertEqual(netmail.first?.subject, "Inbound via Binkp")
    }

    // MARK: - Settings Save / Load / Validation Tests

    func testSettingsSaveAndValidateNodeAndBossConfiguration() throws {
        let suiteName = "AftershockSettingsTest_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var raw = SettingsHelper.RawSettings.defaults()
        raw.sysopName = "Rudi Timmermans"
        raw.stationName = "Belgium Point"
        raw.location = "Antwerp, BE"
        raw.ftnAddrs = "2:292/854.1 2:292/854.2"
        raw.uplinkFtnAddr = "2:292/854"
        raw.uplinkInetAddr = "binkd.example.org"
        raw.uplinkInetPort = "24554"
        raw.uplinkPassword = "sessionpass"
        raw.packetPassword = "PKTPASS"
        raw.useCramMD5 = true
        raw.autoTossAfterPoll = true
        raw.connectionTimeout = "45"
        raw.codepage = "CP437"
        raw.fontSize = 16
        raw.maxMsgNumber = "500"

        let saved = try SettingsHelper.saveSettings(raw, to: defaults)
        XCTAssertEqual(saved.ftnAddresses.count, 2)
        XCTAssertEqual(saved.primaryAddress?.string4D, "2:292/854.1")
        XCTAssertEqual(saved.uplinkFtnAddress.string4D, "2:292/854")
        XCTAssertEqual(saved.effectivePacketPassword, "PKTPASS")
        XCTAssertEqual(saved.connectionTimeout, 45)

        let reloaded = try SettingsHelper.retrieveSettings(from: defaults)
        XCTAssertEqual(reloaded.primaryAddress?.string4D, "2:292/854.1")
        XCTAssertEqual(reloaded.uplinkFtnAddress.string4D, "2:292/854")
        XCTAssertEqual(reloaded.uplinkInetAddress, "binkd.example.org")
        XCTAssertEqual(reloaded.uplinkInetPort, 24554)
        XCTAssertEqual(reloaded.maxMsgNumber, 500)

        // Verify packet password length limit (> 8 chars) is rejected
        raw.packetPassword = "TOOLONGPASSWORD"
        XCTAssertThrowsError(try SettingsHelper.validate(raw)) { error in
            XCTAssertEqual(error as? SettingsHelper.SettingsError, .packetPasswordTooLong)
        }
    }

    // MARK: - Local FidoNet Address Book & Message Composing Tests

    func testAddressBookCRUDAndSearch() throws {
        let abFile = tempRoot.appendingPathComponent("addressbook.json")
        let book = AddressBookStorage(storageFileURL: abFile)

        let boss = try book.save(AddressBookEntry(
            name: "Boss Sysop",
            ftnAddress: "2:292/854",
            systemName: "Belgium Hub BBS",
            notes: "Primary uplink"
        ))
        let point = try book.save(AddressBookEntry(
            name: "Rudi Point",
            ftnAddress: "2:292/854.1",
            systemName: "AfterShock iOS",
            notes: "Mobile point"
        ))

        XCTAssertFalse(boss.isPoint)
        XCTAssertTrue(point.isPoint)
        XCTAssertEqual(book.getEntries().count, 2)
        XCTAssertEqual(book.search(query: "854.1").count, 1)
        XCTAssertEqual(book.search(query: "belgium").first?.id, boss.id)
        XCTAssertEqual(book.find(byAddress: "2:292/854@fidonet")?.id, boss.id)

        // Validation errors
        XCTAssertThrowsError(try book.save(AddressBookEntry(name: "  ", ftnAddress: "2:292/854"))) { error in
            XCTAssertEqual(error as? AddressBookError, .emptyName)
        }
        XCTAssertThrowsError(try book.save(AddressBookEntry(name: "Test", ftnAddress: "not-an-address"))) { error in
            XCTAssertEqual(error as? AddressBookError, .invalidFTNAddress)
        }

        // Delete entry
        book.delete(id: boss.id)
        XCTAssertEqual(book.getEntries().count, 1)
        XCTAssertEqual(book.getEntries().first?.id, point.id)
    }

    func testComposeAndPackNetmailFromAddressBook() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        let processor = PacketProcessor(storage: storage, logger: { _ in })

        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Antwerp, BE"
        settings.origin = "My Belgium Point"
        settings.tearline = "AfterShock Custom"
        settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1")]
        settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854")
        settings.uplinkInetAddress = "boss.example.org"
        settings.uplinkInetPort = 24554
        settings.packetPassword = "PKTPW"
        settings.codepage = "CP437"

        let contact = AddressBookEntry(name: "Friend Sysop", ftnAddress: "2:292/100.5")
        let dest = try XCTUnwrap(contact.parsedAddress)

        let result = try processor.composeAndPackMessage(
            areaTag: MailStorage.netmailTag,
            toName: contact.name,
            destAddress: dest,
            subject: "Hello from iOS",
            body: "Testing outbound Netmail.",
            settings: settings
        )

        XCTAssertEqual(storage.outboundCount(), 1)
        // Sent Netmail must be stored in dedicated SENT_NETMAIL folder, not general NETMAIL
        XCTAssertEqual(result.storedMessage.areaTag, MailStorage.sentNetmailTag)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.netmailTag).count, 0)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.sentNetmailTag).count, 1)
        XCTAssertTrue(result.storedMessage.body.contains("--- AfterShock Custom"))
        XCTAssertTrue(result.storedMessage.body.contains(" * Origin: My Belgium Point (2:292/854.1)"))

        let rawPkt = try Data(contentsOf: result.packetURL)
        let parsed = try FidoPacket.parse(data: rawPkt, defaultCodepage: .cp437)
        XCTAssertEqual(parsed.header.password, "PKTPW")
        XCTAssertEqual(parsed.messages.count, 1)
        XCTAssertTrue(parsed.messages[0].isNetmail)
        XCTAssertEqual(parsed.messages[0].toName, "Friend Sysop")
        XCTAssertEqual(parsed.messages[0].destAddress.string4D, "2:292/100.5")
        XCTAssertEqual(parsed.messages[0].origAddress.string4D, "2:292/854.1")
        XCTAssertEqual(parsed.messages[0].tearline, "--- AfterShock Custom")
        XCTAssertEqual(parsed.messages[0].originLine, " * Origin: My Belgium Point (2:292/854.1)")
    }

    func testTearlineOriginNoDuplicationAndNetmailReplyCleanup() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        let processor = PacketProcessor(storage: storage, logger: { _ in })

        // Verify stripping parenthesized numbers preserves FTN addresses and text
        XCTAssertEqual(PacketProcessor.stripParenthesizedNumbers(from: "Re(2): Hello"), "Re: Hello")
        XCTAssertEqual(PacketProcessor.stripParenthesizedNumbers(from: "Re (12): Hello (3)"), "Re: Hello")
        XCTAssertEqual(PacketProcessor.stripParenthesizedNumbers(from: "Sysop (2)"), "Sysop")
        XCTAssertEqual(PacketProcessor.stripParenthesizedNumbers(from: "Sysop (2:292/854)"), "Sysop (2:292/854)")
        XCTAssertEqual(PacketProcessor.stripParenthesizedNumbers(from: "Hello (Belgium)"), "Hello (Belgium)")

        // Verify stripping parenthesized numbers in Netmail body preserves indentation, newlines, and FTN addresses
        let sampleNetmailBody = """
        From: Rudi Timmermans on 2:292/140
        Light System in Somewhere
          To: Arefix on 2:292/854  Many-
        Glacier (362) in Mortsel B
         * Origin: Many-Glacier (2:292/854)
        """
        let expectedCleanBody = """
        From: Rudi Timmermans on 2:292/140
        Light System in Somewhere
          To: Arefix on 2:292/854  Many-
        Glacier in Mortsel B
         * Origin: Many-Glacier (2:292/854)
        """
        XCTAssertEqual(PacketProcessor.stripParenthesizedNumbersInBody(sampleNetmailBody), expectedCleanBody)

        // Toss an inbound Netmail reply with parenthesized numbers in header/subject/body
        let orig = try FTNAddress(address: "2:292/854")
        let dest = try FTNAddress(address: "2:292/854.1")
        let replyMsg = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            toName: "Rudi Timmermans (1)",
            fromName: "Boss Sysop (2)",
            subject: "Re(2): Node Status (4)",
            areaTag: nil,
            body: sampleNetmailBody,
            msgId: "2:292/854 1122aabb"
        )
        let pktData = FidoPacket(header: FidoPacketHeader(origAddress: orig, destAddress: dest), messages: [replyMsg]).serialize()
        _ = try storage.saveInboundFile(data: pktData, filename: "reply.pkt")
        let summary = processor.processInboundDirectory(settings: nil)
        XCTAssertEqual(summary.messagesTossed, 1)

        let netmail = storage.getMessages(inArea: MailStorage.netmailTag)
        XCTAssertEqual(netmail.count, 1)
        XCTAssertEqual(netmail.first?.fromName, "Boss Sysop")
        XCTAssertEqual(netmail.first?.toName, "Rudi Timmermans")
        XCTAssertEqual(netmail.first?.subject, "Re: Node Status")
        XCTAssertEqual(netmail.first?.body, expectedCleanBody)

        // Verify multi-line header text and signature persist intact with newlines
        let templateSuite = "AftershockMultilineTest_\(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: templateSuite) {
            defer { defaults.removePersistentDomain(forName: templateSuite) }
            var raw = SettingsHelper.RawSettings.defaults()
            raw.sysopName = "Rudi Timmermans"
            raw.stationName = "AfterShock Point"
            raw.location = "Belgium"
            raw.ftnAddrs = "2:292/140"
            raw.uplinkFtnAddr = "2:292/854"
            raw.uplinkInetAddr = "boss.example.org"
            raw.newMessageHeader = "Hello %to%,\nHow are you?"
            raw.replyHeader = "On %date%,\n%from% wrote:"
            raw.signature = "Best regards,\nRudi"

            _ = try SettingsHelper.saveSettings(raw, to: defaults)
            let reloaded = try SettingsHelper.retrieveSettings(from: defaults)
            XCTAssertEqual(reloaded.newMessageHeader, "Hello %to%,\nHow are you?")
            XCTAssertEqual(reloaded.replyHeader, "On %date%,\n%from% wrote:")
            XCTAssertEqual(reloaded.signature, "Best regards,\nRudi")
        }

        // Verify pre-filled tearline & origin in editor body are NOT duplicated when packing
        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Antwerp, BE"
        settings.origin = "AfterShock iOS"
        settings.tearline = "AfterShock/iOS 1.2"
        settings.ftnAddresses = [dest]
        settings.uplinkFtnAddress = orig
        settings.uplinkInetAddress = "boss.example.org"
        settings.uplinkInetPort = 24554

        let prefilledBody = "Hello echo!\n\n--- AfterShock/iOS 1.2\n * Origin: AfterShock iOS (2:292/854.1)"
        let echoPacked = try processor.composeAndPackMessage(
            areaTag: "FIDOTEST",
            toName: "All",
            destAddress: nil,
            subject: "Echo Origin Check",
            body: prefilledBody,
            settings: settings
        )
        let tearMatches = echoPacked.storedMessage.body.components(separatedBy: "--- AfterShock/iOS 1.2").count - 1
        let originMatches = echoPacked.storedMessage.body.components(separatedBy: " * Origin: AfterShock iOS (2:292/854.1)").count - 1
        XCTAssertEqual(tearMatches, 1)
        XCTAssertEqual(originMatches, 1)
    }

    func testSentNetmailMigrationAndAppearanceModeSettings() throws {
        // Seed an outbound message directly inside NETMAIL, then re-open MailStorage to verify migration
        let initialStorage = MailStorage(rootDirectory: tempRoot)
        let legacyOutbound = StoredMessage(
            areaTag: MailStorage.netmailTag,
            fromName: "Rudi",
            toName: "Boss",
            fromAddress: "2:292/854.1",
            toAddress: "2:292/854",
            subject: "Legacy Outbound",
            date: Date(),
            dateString: "29 Dec 26  10:00:00",
            body: "Sent before v1.2",
            kludges: [],
            msgId: "2:292/854.1 dead0001",
            replyId: nil,
            isRead: true,
            isOutbound: true,
            isSent: true
        )
        _ = initialStorage.addMessages([legacyOutbound])

        let migratedStorage = MailStorage(rootDirectory: tempRoot)
        XCTAssertEqual(migratedStorage.getMessages(inArea: MailStorage.netmailTag).count, 0)
        XCTAssertEqual(migratedStorage.getMessages(inArea: MailStorage.sentNetmailTag).count, 1)
        XCTAssertEqual(migratedStorage.getMessages(inArea: MailStorage.sentNetmailTag).first?.subject, "Legacy Outbound")

        // Verify SENT_NETMAIL and DUPLICATES cannot be deleted and do not count as regular echo areas
        migratedStorage.deleteArea(tag: MailStorage.sentNetmailTag)
        migratedStorage.deleteArea(tag: MailStorage.duplicateEchomailTag)
        XCTAssertTrue(migratedStorage.getAreas().contains(where: { $0.tag == MailStorage.sentNetmailTag }))
        XCTAssertTrue(migratedStorage.getAreas().contains(where: { $0.tag == MailStorage.duplicateEchomailTag }))
        XCTAssertEqual(migratedStorage.getAreas().filter { !$0.isSystemFolder }.count, 0)

        // Verify Dark Mode appearance setting persistence
        let suiteName = "AftershockAppearanceTest_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(SettingsHelper.loadRawSettings(from: defaults).appearanceMode, "system")
        SettingsHelper.persistAppearancePreferences(fontSize: 18, useFixedWidthFont: true, appearanceMode: "dark", to: defaults)
        let loaded = SettingsHelper.loadRawSettings(from: defaults)
        XCTAssertEqual(loaded.fontSize, 18)
        XCTAssertTrue(loaded.useFixedWidthFont)
        XCTAssertEqual(loaded.appearanceMode, "dark")
    }

    // MARK: - Scheduled Auto-Poll Tests

    func testScheduledPollTimeAndNextFireDate() throws {
        let parsed = try ScheduledPollTime.parseList("20:00, 08:00, 08:00, 14:30")
        XCTAssertEqual(parsed.map { $0.formatted }, ["08:00", "14:30", "20:00"])
        XCTAssertEqual(ScheduledPollTime.formatList(parsed), "08:00, 14:30, 20:00")

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!

        // At 10:00 UTC, next poll should be today at 14:30 UTC
        let morning = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 10, minute: 0, second: 0))!
        let nextSameDay = try XCTUnwrap(PollScheduler.nextFireDate(from: morning, times: parsed, calendar: cal))
        let comps1 = cal.dateComponents([.day, .hour, .minute], from: nextSameDay)
        XCTAssertEqual(comps1.day, 29)
        XCTAssertEqual(comps1.hour, 14)
        XCTAssertEqual(comps1.minute, 30)

        // At 21:00 UTC, all today's slots passed -> next poll should be tomorrow at 08:00 UTC
        let lateNight = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 21, minute: 0, second: 0))!
        let nextTomorrow = try XCTUnwrap(PollScheduler.nextFireDate(from: lateNight, times: parsed, calendar: cal))
        let comps2 = cal.dateComponents([.day, .hour, .minute], from: nextTomorrow)
        XCTAssertEqual(comps2.day, 30)
        XCTAssertEqual(comps2.hour, 8)
        XCTAssertEqual(comps2.minute, 0)

        // Empty schedule returns nil
        XCTAssertNil(PollScheduler.nextFireDate(from: morning, times: [], calendar: cal))

        // Invalid time string throws badAutoPollTimes
        XCTAssertThrowsError(try ScheduledPollTime.parseList("25:99")) { error in
            XCTAssertEqual(error as? SettingsHelper.SettingsError, .badAutoPollTimes)
        }
    }

    func testAutoPollSettingsValidation() throws {
        var raw = SettingsHelper.RawSettings.defaults()
        raw.sysopName = "Rudi"
        raw.stationName = "Point"
        raw.location = "Belgium"
        raw.ftnAddrs = "2:292/854.1"
        raw.uplinkFtnAddr = "2:292/854"
        raw.uplinkInetAddr = "binkd.example.org"
        raw.autoPollEnabled = true
        raw.autoPollTimes = "06:00, 18:30"

        let validated = try SettingsHelper.validate(raw)
        XCTAssertTrue(validated.autoPollEnabled)
        XCTAssertEqual(validated.autoPollTimes.map { $0.formatted }, ["06:00", "18:30"])

        // Enabling auto-poll with empty schedule must fail with .noAutoPollTimes
        raw.autoPollTimes = ""
        XCTAssertThrowsError(try SettingsHelper.validate(raw)) { error in
            XCTAssertEqual(error as? SettingsHelper.SettingsError, .noAutoPollTimes)
        }
    }

    func testAreaDescriptionUnreadCountsAndFixedWidthFont() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        storage.ensureAreaExists(tag: "AFTERSHOCK", description: "AfterShock Support Echo")

        var areas = storage.getAreas()
        let echo = try XCTUnwrap(areas.first(where: { $0.tag == "AFTERSHOCK" }))
        XCTAssertEqual(echo.areaDescription, "AfterShock Support Echo")

        storage.updateAreaDescription(tag: "AFTERSHOCK", description: "Updated Description")
        areas = storage.getAreas()
        XCTAssertEqual(areas.first(where: { $0.tag == "AFTERSHOCK" })?.areaDescription, "Updated Description")

        let netMsg = StoredMessage(
            areaTag: MailStorage.netmailTag,
            fromName: "Boss",
            toName: "Rudi",
            fromAddress: "2:292/854",
            toAddress: "2:292/854.1",
            subject: "Netmail Test",
            date: Date(),
            dateString: "26 Oct 13  17:44:00",
            body: "Hello",
            kludges: [],
            msgId: "2:292/854 00000001",
            replyId: nil,
            isRead: false
        )
        let echoMsg = StoredMessage(
            areaTag: "AFTERSHOCK",
            fromName: "Rudi Timmermans",
            toName: "All",
            fromAddress: "1:1/140",
            toAddress: "1:1/140",
            subject: "The Echo",
            date: Date(),
            dateString: "26 Oct 13  17:44:00",
            body: "Hi All!",
            kludges: [],
            msgId: "1:1/140 00000002",
            replyId: nil,
            isRead: false
        )
        _ = storage.addMessages([netMsg, echoMsg])
        let counts = storage.totalUnreadCounts()
        XCTAssertEqual(counts.netmail, 1)
        XCTAssertEqual(counts.echoes, 1)

        // Verify useFixedWidthFont defaults to false and persists when enabled
        let suiteName = "AftershockFontTest_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var raw = SettingsHelper.RawSettings.defaults()
        XCTAssertFalse(raw.useFixedWidthFont)
        raw.sysopName = "Rudi"
        raw.stationName = "Point"
        raw.location = "Belgium"
        raw.ftnAddrs = "2:292/854.1"
        raw.uplinkFtnAddr = "2:292/854"
        raw.uplinkInetAddr = "binkd.example.org"
        raw.useFixedWidthFont = true

        let saved = try SettingsHelper.saveSettings(raw, to: defaults)
        XCTAssertTrue(saved.useFixedWidthFont)
        let reloaded = try SettingsHelper.retrieveSettings(from: defaults)
        XCTAssertTrue(reloaded.useFixedWidthFont)
    }

    func testPollCrashSafetyRegressions() {
        // Negative file size in malformed M_FILE must be rejected
        XCTAssertNil(BinkpFileInfo.parse("bad.pkt -5 1700000000 0"))
        XCTAssertNotNil(BinkpFileInfo.parse("good.pkt 0 1700000000 0"))

        // Concurrent rapid logging and snapshot reading must stay consistent without crashing
        let group = DispatchGroup()
        let bgQueue = DispatchQueue(label: "com.asvcorp.Aftershock.TestBurst", attributes: .concurrent)
        for i in 0..<50 {
            group.enter()
            bgQueue.async {
                Logger.instance.log(message: "Burst line \(i)")
                _ = Logger.instance.snapshot().map { $0.formattedLine }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)
        XCTAssertFalse(Logger.instance.snapshot().isEmpty)

        // Truncated/corrupt ZIP data must throw rather than trap
        XCTAssertThrowsError(try ZipBundleExtractor.extract(data: Data([0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0xFF, count: 18))))
    }

    // MARK: - Nodelist Tests

    func testNodelistParserAndLookup() throws {
        let sampleNodelist = """
        ;A FidoNet Nodelist for Friday, December 26, 2026 -- Day number 360 : 12345
        ;S Test header
        Zone,2,Eur_Zone_2,Antwerp_BE,Ward_Dossche,-Unpublished-,300,CM,IBN
        Region,29,Region_29_Belgium,Belgium,Region_Coord,-Unpublished-,300,CM
        Host,292,Belgium_Net,Antwerp_BE,Net_Host,-Unpublished-,300,CM,IBN
        Hub,100,Antwerp_Hub,Antwerp_BE,Hub_Sysop,-Unpublished-,300,CM,IBN
        ,140,AfterShock_BBS,Antwerp_BE,Rudi_Timmermans,-Unpublished-,300,CM,IBN:aftershock.example.org
        ,854,Many-Glacier,Mortsel_BE,Boss_Sysop,-Unpublished-,300,CM,IBN
        Pvt,900,Private_System,Brussels_BE,Jane_Doe,-Unpublished-,300,MO
        Down,901,Offline_BBS,Ghent_BE,Old_Sysop,-Unpublished-,300
        Zone,1,North_America,USA,Zone_1_Coord,-Unpublished-,300,CM,IBN
        Host,103,Orange_County,California_US,John_Smith,-Unpublished-,300,CM
        ,705,Pacific_BBS,Irvine_US,Alice_Jones,-Unpublished-,300,CM,IBN
        \u{1A}
        """

        let parsed = NodelistParser.parse(text: sampleNodelist)
        XCTAssertTrue(parsed.headerSummary.contains("Day number 360"))
        XCTAssertEqual(parsed.entries.count, 11)

        let manager = NodelistManager(storageDirectory: tempRoot.appendingPathComponent("nodelist_test", isDirectory: true), logger: { _ in })
        let meta = try manager.importRawNodelist(
            data: Data(sampleNodelist.utf8),
            filename: "nodelist.360",
            sourceURL: SettingsHelper.DEFAULT_NODELIST_URL
        )
        XCTAssertEqual(meta.nodeCount, 11)
        XCTAssertEqual(meta.filename, "nodelist.360")
        XCTAssertEqual(manager.availableZones(), [1, 2])

        // Exact address lookup (both 3D and .0 point form)
        let rudi = try XCTUnwrap(manager.find(byAddress: "2:292/140.0"))
        XCTAssertEqual(rudi.address, "2:292/140")
        XCTAssertEqual(rudi.sysopName, "Rudi Timmermans")
        XCTAssertEqual(rudi.systemName, "AfterShock BBS")
        XCTAssertEqual(rudi.location, "Antwerp BE")
        XCTAssertEqual(rudi.flags, "CM,IBN:aftershock.example.org")

        // AddressBookEntry conversion for composing directly to a node
        let abEntry = rudi.toAddressBookEntry()
        XCTAssertEqual(abEntry.name, "Rudi Timmermans")
        XCTAssertEqual(abEntry.displayAddress, "2:292/140")
        XCTAssertEqual(abEntry.systemName, "AfterShock BBS")

        // Search by sysop, address, city, and zone filter
        let byName = manager.search(query: "rudi")
        XCTAssertEqual(byName.first?.address, "2:292/140")

        let byAddr = manager.search(query: "2:292/854")
        XCTAssertEqual(byAddr.first?.systemName, "Many-Glacier")

        let zone1Only = manager.search(query: "BBS", zone: 1)
        XCTAssertEqual(zone1Only.count, 1)
        XCTAssertEqual(zone1Only.first?.address, "1:103/705")

        // Verify persistence across new NodelistManager instance
        let reloaded = NodelistManager(storageDirectory: tempRoot.appendingPathComponent("nodelist_test", isDirectory: true), logger: { _ in })
        XCTAssertEqual(reloaded.metadata?.nodeCount, 11)
        XCTAssertEqual(reloaded.find(byAddress: "2:292/140")?.sysopName, "Rudi Timmermans")

        // Verify PKZIP-compressed nodelist payload decoding
        let zipData = ZipBundleExtractor.createStoredZip(entries: [
            ZipBundleEntry(filename: "nodelist.360", data: Data(sampleNodelist.utf8))
        ])
        let decodedZip = try XCTUnwrap(NodelistManager.decodePayload(zipData, suggestedFilename: "nodelist.z60"))
        XCTAssertEqual(decodedZip.filename, "nodelist.360")
        XCTAssertEqual(NodelistParser.parse(text: decodedZip.text).entries.count, 11)
    }

    func testNodelistURLResolutionScheduleAndSettings() throws {
        // nodelist.fidonet.cc/nodelists resolves to the stable latest endpoint
        let resolvedDefault = NodelistManager.resolveDownloadURL(from: "https://nodelist.fidonet.cc/nodelists")
        XCTAssertEqual(resolvedDefault?.absoluteString, "https://nodelist.fidonet.cc/download/latest?domain=fidonet")

        let resolvedDomain = NodelistManager.resolveDownloadURL(from: "https://nodelist.fidonet.cc/nodelists?domain=fsxnet")
        XCTAssertEqual(resolvedDomain?.absoluteString, "https://nodelist.fidonet.cc/download/latest?domain=fsxnet")

        let customDirect = NodelistManager.resolveDownloadURL(from: "https://example.org/files/nodelist.360")
        XCTAssertEqual(customDirect?.absoluteString, "https://example.org/files/nodelist.360")

        // HTML index fallback extraction
        let html = "<html><body><a href=\"/download/nodelist/fidonet/2026/nodelist.360\">Download</a></body></html>"
        let baseURL = URL(string: "https://nodelist.fidonet.cc/nodelists")!
        let extracted = NodelistManager.extractNodelistLink(fromHTML: html, baseURL: baseURL)
        XCTAssertEqual(extracted?.absoluteString, "https://nodelist.fidonet.cc/download/nodelist/fidonet/2026/nodelist.360")

        // Daily / Weekly / Manual update due checks
        let now = Date()
        let twoHoursAgo = now.addingTimeInterval(-2 * 3600)
        let twoDaysAgo = now.addingTimeInterval(-2 * 86400)
        let eightDaysAgo = now.addingTimeInterval(-8 * 86400)

        XCTAssertTrue(NodelistManager.isUpdateDue(frequency: "daily", lastUpdated: nil, now: now))
        XCTAssertFalse(NodelistManager.isUpdateDue(frequency: "daily", lastUpdated: twoHoursAgo, now: now))
        XCTAssertTrue(NodelistManager.isUpdateDue(frequency: "daily", lastUpdated: twoDaysAgo, now: now))

        XCTAssertTrue(NodelistManager.isUpdateDue(frequency: "weekly", lastUpdated: nil, now: now))
        XCTAssertFalse(NodelistManager.isUpdateDue(frequency: "weekly", lastUpdated: twoDaysAgo, now: now))
        XCTAssertTrue(NodelistManager.isUpdateDue(frequency: "weekly", lastUpdated: eightDaysAgo, now: now))

        XCTAssertFalse(NodelistManager.isUpdateDue(frequency: "manual", lastUpdated: nil, now: now))
        XCTAssertFalse(NodelistManager.isUpdateDue(frequency: "manual", lastUpdated: eightDaysAgo, now: now))

        // SettingsHelper persistence & validation
        let suiteName = "AftershockNodelistSettingsTest_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        SettingsHelper.persistNodelistPreferences(
            enabled: true,
            frequency: "daily",
            url: "https://nodelist.fidonet.cc/nodelists",
            to: defaults
        )
        let loaded = SettingsHelper.loadRawSettings(from: defaults)
        XCTAssertTrue(loaded.nodelistEnabled)
        XCTAssertEqual(loaded.nodelistUpdateFrequency, "daily")
        XCTAssertEqual(loaded.nodelistURL, "https://nodelist.fidonet.cc/nodelists")

        var invalidRaw = SettingsHelper.RawSettings.defaults()
        invalidRaw.sysopName = "Rudi"
        invalidRaw.stationName = "Point"
        invalidRaw.location = "Belgium"
        invalidRaw.ftnAddrs = "2:292/140"
        invalidRaw.uplinkFtnAddr = "2:292/854"
        invalidRaw.uplinkInetAddr = "binkd.example.org"
        invalidRaw.nodelistURL = "ftp://invalid.example.org/nodelist"
        XCTAssertThrowsError(try SettingsHelper.validate(invalidRaw)) { error in
            XCTAssertEqual(error as? SettingsHelper.SettingsError, .badNodelistURL)
        }
    }

    func testMailStorageCachePersistenceAndNodelistAsyncSearch() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        let msg1 = StoredMessage(
            areaTag: "FIDOTEST",
            fromName: "Alice",
            toName: "All",
            fromAddress: "2:292/100",
            toAddress: "2:292/854",
            subject: "First",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            dateString: "14 Nov 23  22:13:20",
            body: "Hello 1",
            kludges: [],
            msgId: "2:292/100 00000001",
            replyId: nil,
            isRead: false
        )
        let msg2 = StoredMessage(
            areaTag: "FIDOTEST",
            fromName: "Bob",
            toName: "All",
            fromAddress: "2:292/101",
            toAddress: "2:292/854",
            subject: "Second",
            date: Date(timeIntervalSince1970: 1_700_000_100),
            dateString: "14 Nov 23  22:15:00",
            body: "Hello 2",
            kludges: [],
            msgId: "2:292/101 00000002",
            replyId: nil,
            isRead: false
        )
        XCTAssertEqual(storage.addMessages([msg1, msg2]), 2)
        XCTAssertEqual(storage.totalUnreadCounts().echoes, 2)

        // Marking a message read updates in-memory cache immediately and persists after flush
        storage.markMessageRead(id: msg1.id, inArea: "FIDOTEST")
        XCTAssertEqual(storage.totalUnreadCounts().echoes, 1)

        let asyncLoadExp = expectation(description: "getMessagesAsync returns cached messages")
        storage.getMessagesAsync(inArea: "FIDOTEST") { loaded in
            XCTAssertEqual(loaded.count, 2)
            XCTAssertEqual(loaded.first?.id, msg2.id)
            XCTAssertEqual(loaded.first?.isRead, false)
            XCTAssertEqual(loaded.last?.id, msg1.id)
            XCTAssertEqual(loaded.last?.isRead, true)
            asyncLoadExp.fulfill()
        }
        wait(for: [asyncLoadExp], timeout: 2.0)

        storage.flushPendingWrites()

        let reopened = MailStorage(rootDirectory: tempRoot)
        let persisted = reopened.getMessages(inArea: "FIDOTEST")
        XCTAssertEqual(persisted.count, 2)
        XCTAssertEqual(persisted.first?.id, msg2.id)
        XCTAssertEqual(persisted.first?.isRead, false)
        XCTAssertEqual(persisted.last?.id, msg1.id)
        XCTAssertEqual(persisted.last?.isRead, true)
        XCTAssertEqual(reopened.totalUnreadCounts().echoes, 1)

        // Verify deleteArea clears both cache and disk cleanly
        reopened.deleteArea(tag: "FIDOTEST")
        XCTAssertTrue(reopened.getMessages(inArea: "FIDOTEST").isEmpty)
        reopened.flushPendingWrites()
        let reopenedAfterDelete = MailStorage(rootDirectory: tempRoot)
        XCTAssertTrue(reopenedAfterDelete.getMessages(inArea: "FIDOTEST").isEmpty)

        // Verify NodelistManager async search with multi-token query and zone filter
        let sampleNodelist = """
        Zone,2,Eur_Zone_2,Antwerp_BE,Ward_Dossche,-Unpublished-,300,CM,IBN
        Host,292,Belgium_Net,Antwerp_BE,Net_Host,-Unpublished-,300,CM,IBN
        ,140,AfterShock_BBS,Antwerp_BE,Rudi_Timmermans,-Unpublished-,300,CM,IBN
        Zone,1,North_America,USA,Zone_1_Coord,-Unpublished-,300,CM,IBN
        Host,103,Orange_County,California_US,John_Smith,-Unpublished-,300,CM
        ,705,Pacific_BBS,Irvine_US,Alice_Jones,-Unpublished-,300,CM
        """
        let manager = NodelistManager(storageDirectory: tempRoot.appendingPathComponent("nodelist_async", isDirectory: true), logger: { _ in })
        _ = try manager.importRawNodelist(data: Data(sampleNodelist.utf8), filename: "nodelist.001", sourceURL: SettingsHelper.DEFAULT_NODELIST_URL)

        let searchExp = expectation(description: "searchAsync returns zones and matching entries")
        manager.searchAsync(query: "rudi antwerp", zone: 2) { zones, results in
            XCTAssertEqual(zones, [1, 2])
            XCTAssertEqual(results.count, 1)
            XCTAssertEqual(results.first?.address, "2:292/140")
            searchExp.fulfill()
        }
        wait(for: [searchExp], timeout: 2.0)
    }

    func testDeleteAllSentNetmailsAndDuplicateEchomailsFolder() throws {
        let storage = MailStorage(rootDirectory: tempRoot)

        // 1. Seed inbound Netmail and multiple Sent Netmails
        let inboundNetmail = StoredMessage(
            areaTag: MailStorage.netmailTag,
            fromName: "Alice",
            toName: "Rudi",
            fromAddress: "2:292/100",
            toAddress: "2:292/854.1",
            subject: "Inbound Netmail",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            dateString: "14 Nov 23  22:13:20",
            body: "Hello Rudi",
            kludges: [],
            msgId: "2:292/100 00001001",
            replyId: nil,
            isRead: false
        )
        let sent1 = StoredMessage(
            areaTag: MailStorage.sentNetmailTag,
            fromName: "Rudi",
            toName: "Alice",
            fromAddress: "2:292/854.1",
            toAddress: "2:292/100",
            subject: "Sent 1",
            date: Date(timeIntervalSince1970: 1_700_000_100),
            dateString: "14 Nov 23  22:15:00",
            body: "Reply 1",
            kludges: [],
            msgId: "2:292/854.1 00001002",
            replyId: nil,
            isRead: true,
            isOutbound: true,
            isSent: true
        )
        let sent2 = StoredMessage(
            areaTag: MailStorage.sentNetmailTag,
            fromName: "Rudi",
            toName: "Bob",
            fromAddress: "2:292/854.1",
            toAddress: "2:292/101",
            subject: "Sent 2",
            date: Date(timeIntervalSince1970: 1_700_000_200),
            dateString: "14 Nov 23  22:16:40",
            body: "Reply 2",
            kludges: [],
            msgId: "2:292/854.1 00001003",
            replyId: nil,
            isRead: true,
            isOutbound: true,
            isSent: true
        )
        XCTAssertEqual(storage.addMessages([inboundNetmail, sent1, sent2]), 3)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.sentNetmailTag).count, 2)

        // Duplicate Netmail must NOT be moved to the echo-mail DUPLICATES folder
        XCTAssertEqual(storage.addMessages([inboundNetmail]), 0)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.duplicateEchomailTag).count, 0)

        // Delete all sent netmails at once; inbound Netmail and SENT_NETMAIL folder must remain
        let deletedSent = storage.deleteAllMessages(inArea: MailStorage.sentNetmailTag)
        XCTAssertEqual(deletedSent, 2)
        XCTAssertTrue(storage.getMessages(inArea: MailStorage.sentNetmailTag).isEmpty)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.netmailTag).count, 1)
        XCTAssertEqual(storage.getAreas().first(where: { $0.isSentNetmail })?.totalCount, 0)
        storage.flushPendingWrites()

        // 2. Duplicate echo-mails (including normalized MSGID variants) must move to DUPLICATES
        let echoOriginal = StoredMessage(
            areaTag: "FIDOTEST",
            fromName: "Alice",
            toName: "All",
            fromAddress: "2:292/100",
            toAddress: "2:292/854",
            subject: "Echo Subject",
            date: Date(timeIntervalSince1970: 1_700_000_300),
            dateString: "14 Nov 23  22:18:20",
            body: "Echo body",
            kludges: [],
            msgId: "2:292/100 0000beef",
            replyId: nil,
            isRead: false
        )
        let echoDupSameMsgId = StoredMessage(
            areaTag: "FIDOTEST",
            fromName: "Alice",
            toName: "All",
            fromAddress: "2:292/100",
            toAddress: "2:292/854",
            subject: "Echo Subject",
            date: Date(timeIntervalSince1970: 1_700_000_305),
            dateString: "14 Nov 23  22:18:25",
            body: "Echo body",
            kludges: [],
            msgId: "2:292/100.0@fidonet 0000BEEF",
            replyId: nil,
            isRead: false
        )
        XCTAssertEqual(storage.addMessages([echoOriginal, echoDupSameMsgId]), 1)
        XCTAssertEqual(storage.getMessages(inArea: "FIDOTEST").count, 1)

        // Second duplicate in another echo area
        let echo2 = StoredMessage(
            areaTag: "AFTERSHOCK",
            fromName: "Bob",
            toName: "All",
            fromAddress: "2:292/101",
            toAddress: "2:292/854",
            subject: "Support Post",
            date: Date(timeIntervalSince1970: 1_700_000_400),
            dateString: "14 Nov 23  22:20:00",
            body: "Hello support",
            kludges: [],
            msgId: "2:292/101 0000cafe",
            replyId: nil,
            isRead: false
        )
        XCTAssertEqual(storage.addMessages([echo2]), 1)
        XCTAssertEqual(storage.addMessages([echo2]), 0)

        let dupes = storage.getMessages(inArea: MailStorage.duplicateEchomailTag)
        XCTAssertEqual(dupes.count, 2)
        XCTAssertEqual(Set(dupes.compactMap { $0.originalAreaTag }), Set(["FIDOTEST", "AFTERSHOCK"]))
        XCTAssertEqual(storage.totalUnreadCounts().echoes, 2)

        // Delete all duplicate echo-mails at once and verify persistence across reload
        let deletedDupes = storage.deleteAllMessages(inArea: MailStorage.duplicateEchomailTag)
        XCTAssertEqual(deletedDupes, 2)
        XCTAssertTrue(storage.getMessages(inArea: MailStorage.duplicateEchomailTag).isEmpty)
        XCTAssertEqual(storage.getAreas().first(where: { $0.isDuplicates })?.totalCount, 0)
        storage.flushPendingWrites()

        let reopened = MailStorage(rootDirectory: tempRoot)
        XCTAssertTrue(reopened.getMessages(inArea: MailStorage.sentNetmailTag).isEmpty)
        XCTAssertTrue(reopened.getMessages(inArea: MailStorage.duplicateEchomailTag).isEmpty)
        XCTAssertEqual(reopened.getMessages(inArea: MailStorage.netmailTag).count, 1)
        XCTAssertEqual(reopened.getMessages(inArea: "FIDOTEST").count, 1)
        XCTAssertEqual(reopened.getMessages(inArea: "AFTERSHOCK").count, 1)
    }

    func testMessagesSortedNewestFirstAcrossAllFoldersAndPruning() throws {
        let storage = MailStorage(rootDirectory: tempRoot)

        let tOld = Date(timeIntervalSince1970: 1_700_000_100)
        let tMid = Date(timeIntervalSince1970: 1_700_000_200)
        let tNew = Date(timeIntervalSince1970: 1_700_000_300)

        func makeMsg(area: String, subject: String, date: Date, msgId: String, isOutbound: Bool = false) -> StoredMessage {
            return StoredMessage(
                areaTag: area,
                fromName: "Alice",
                toName: "Bob",
                fromAddress: "2:292/100",
                toAddress: "2:292/854",
                subject: subject,
                date: date,
                dateString: FidoPacket.formatFTS1Date(date),
                body: "Body \(subject)",
                kludges: [],
                msgId: msgId,
                replyId: nil,
                isRead: false,
                isOutbound: isOutbound,
                isSent: isOutbound
            )
        }

        // Insert out-of-order messages into Echomail, Netmail, and Sent Netmail
        let echoMsgs = [
            makeMsg(area: "FIDOTEST", subject: "Mid", date: tMid, msgId: "2:292/100 00000002"),
            makeMsg(area: "FIDOTEST", subject: "Old", date: tOld, msgId: "2:292/100 00000001"),
            makeMsg(area: "FIDOTEST", subject: "New", date: tNew, msgId: "2:292/100 00000003")
        ]
        let netMsgs = [
            makeMsg(area: MailStorage.netmailTag, subject: "NetOld", date: tOld, msgId: "2:292/100 00000011"),
            makeMsg(area: MailStorage.netmailTag, subject: "NetNew", date: tNew, msgId: "2:292/100 00000013"),
            makeMsg(area: MailStorage.netmailTag, subject: "NetMid", date: tMid, msgId: "2:292/100 00000012")
        ]
        let sentMsgs = [
            makeMsg(area: MailStorage.sentNetmailTag, subject: "SentOld", date: tOld, msgId: "2:292/100 00000021", isOutbound: true),
            makeMsg(area: MailStorage.sentNetmailTag, subject: "SentNew", date: tNew, msgId: "2:292/100 00000023", isOutbound: true),
            makeMsg(area: MailStorage.sentNetmailTag, subject: "SentMid", date: tMid, msgId: "2:292/100 00000022", isOutbound: true)
        ]

        XCTAssertEqual(storage.addMessages(echoMsgs + netMsgs + sentMsgs), 9)

        XCTAssertEqual(storage.getMessages(inArea: "FIDOTEST").map { $0.subject }, ["New", "Mid", "Old"])
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.netmailTag).map { $0.subject }, ["NetNew", "NetMid", "NetOld"])
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.sentNetmailTag).map { $0.subject }, ["SentNew", "SentMid", "SentOld"])

        // Area metadata lastMessageDate must track the newest message
        XCTAssertEqual(storage.getAreas().first(where: { $0.tag == "FIDOTEST" })?.lastMessageDate, tNew)
        XCTAssertEqual(storage.getAreas().first(where: { $0.tag == MailStorage.netmailTag })?.lastMessageDate, tNew)
        XCTAssertEqual(storage.getAreas().first(where: { $0.tag == MailStorage.sentNetmailTag })?.lastMessageDate, tNew)

        // Duplicates folder must also be sorted newest-first
        XCTAssertEqual(storage.addMessages([echoMsgs[1], echoMsgs[2], echoMsgs[0]]), 0)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.duplicateEchomailTag).map { $0.subject }, ["New", "Mid", "Old"])

        // Retention pruning (maxMessagesPerArea) must keep the newest messages, not the oldest
        let prunedMsgs = [
            makeMsg(area: "PRUNE.ECHO", subject: "P1", date: tOld, msgId: "2:292/100 00000031"),
            makeMsg(area: "PRUNE.ECHO", subject: "P3", date: tNew, msgId: "2:292/100 00000033"),
            makeMsg(area: "PRUNE.ECHO", subject: "P2", date: tMid, msgId: "2:292/100 00000032")
        ]
        XCTAssertEqual(storage.addMessages(prunedMsgs, maxMessagesPerArea: 2), 3)
        XCTAssertEqual(storage.getMessages(inArea: "PRUNE.ECHO").map { $0.subject }, ["P3", "P2"])

        let detailedPrunedMsgs = [
            makeMsg(area: "PRUNE.DETAILED", subject: "D1", date: tOld, msgId: "2:292/100 00000034"),
            makeMsg(area: "PRUNE.DETAILED", subject: "D3", date: tNew, msgId: "2:292/100 00000036"),
            makeMsg(area: "PRUNE.DETAILED", subject: "D2", date: tMid, msgId: "2:292/100 00000035")
        ]
        let detailedResult = storage.addMessagesDetailed(detailedPrunedMsgs, maxMessagesPerArea: 2)
        XCTAssertEqual(detailedResult.insertedCount, 3)
        XCTAssertEqual(Set(detailedResult.keptMessages.map { $0.subject }), Set(["D3", "D2"]))

        // Legacy oldest-first JSON already persisted on disk must be sorted newest-first on load
        let legacyArea = "LEGACY.ECHO"
        let legacyHash = FidoCrypto.encodeHex(FidoCrypto.md5(Data(legacyArea.utf8)))
        let legacyURL = storage.msgbaseDirectory.appendingPathComponent("area_\(legacyHash).json")
        let legacyEncoder = JSONEncoder()
        legacyEncoder.dateEncodingStrategy = .iso8601
        let legacyPayload = try legacyEncoder.encode([
            makeMsg(area: legacyArea, subject: "LegacyOld", date: tOld, msgId: "2:292/100 00000041"),
            makeMsg(area: legacyArea, subject: "LegacyMid", date: tMid, msgId: "2:292/100 00000042"),
            makeMsg(area: legacyArea, subject: "LegacyNew", date: tNew, msgId: "2:292/100 00000043")
        ])
        try legacyPayload.write(to: legacyURL, options: .atomic)

        let freshStorage = MailStorage(rootDirectory: tempRoot)
        XCTAssertEqual(freshStorage.getMessages(inArea: legacyArea).map { $0.subject }, ["LegacyNew", "LegacyMid", "LegacyOld"])
    }

    func testDuplicatesFolderAlwaysSortedLastInEchoAreas() throws {
        let storage = MailStorage(rootDirectory: tempRoot)

        storage.ensureAreaExists(tag: "ZZZ.ECHO", description: "Last alphabetically")
        storage.ensureAreaExists(tag: "AFTERSHOCK", description: "First alphabetically")
        storage.ensureAreaExists(tag: "FIDOTEST", description: "Middle alphabetically")
        storage.ensureAreaExists(tag: "~TILDE.ECHO", description: "After Z in ASCII")

        let expectedAllTags = [
            MailStorage.netmailTag,
            MailStorage.sentNetmailTag,
            "AFTERSHOCK",
            "FIDOTEST",
            "ZZZ.ECHO",
            "~TILDE.ECHO",
            MailStorage.duplicateEchomailTag
        ]
        XCTAssertEqual(storage.getAreas().map { $0.tag }, expectedAllTags)

        let echoAreas = storage.getAreas().filter { !$0.isNetmailFolder }
        XCTAssertEqual(echoAreas.map { $0.tag }, [
            "AFTERSHOCK",
            "FIDOTEST",
            "ZZZ.ECHO",
            "~TILDE.ECHO",
            MailStorage.duplicateEchomailTag
        ])
        XCTAssertEqual(echoAreas.last?.isDuplicates, true)

        // Adding a duplicate message must keep DUPLICATES at the very end
        let echoMsg = StoredMessage(
            areaTag: "AFTERSHOCK",
            fromName: "Alice",
            toName: "All",
            fromAddress: "2:292/100",
            toAddress: "2:292/854",
            subject: "Dup Test",
            date: Date(timeIntervalSince1970: 1_700_000_500),
            dateString: "14 Nov 23  22:21:40",
            body: "Body",
            kludges: [],
            msgId: "2:292/100 0000aaaa",
            replyId: nil
        )
        XCTAssertEqual(storage.addMessages([echoMsg, echoMsg]), 1)
        XCTAssertEqual(storage.getAreas().filter { !$0.isNetmailFolder }.last?.tag, MailStorage.duplicateEchomailTag)
        storage.flushPendingWrites()

        // Persisted areas.json with legacy order (DUPLICATES before echo areas) must still load with DUPLICATES last
        let legacyAreas = [
            MessageArea(tag: MailStorage.netmailTag),
            MessageArea(tag: MailStorage.sentNetmailTag),
            MessageArea(tag: MailStorage.duplicateEchomailTag),
            MessageArea(tag: "AFTERSHOCK"),
            MessageArea(tag: "ZZZ.ECHO")
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let legacyData = try encoder.encode(legacyAreas)
        let areasURL = storage.msgbaseDirectory.appendingPathComponent("areas.json")
        try legacyData.write(to: areasURL, options: .atomic)

        let reopened = MailStorage(rootDirectory: tempRoot)
        let reopenedEchoes = reopened.getAreas().filter { !$0.isNetmailFolder }
        XCTAssertEqual(reopenedEchoes.map { $0.tag }, [
            "AFTERSHOCK",
            "ZZZ.ECHO",
            MailStorage.duplicateEchomailTag
        ])
    }

    // MARK: - Notification Tests

    func testNotificationFilteringForNetmailAndPersonalEchomail() {
        let baseDate = Date(timeIntervalSince1970: 1_700_100_000)

        func makeMsg(
            area: String,
            from: String = "Alice",
            to: String,
            subject: String,
            isRead: Bool = false,
            isOutbound: Bool = false,
            offset: TimeInterval = 0
        ) -> StoredMessage {
            return StoredMessage(
                areaTag: area,
                fromName: from,
                toName: to,
                fromAddress: "2:292/100",
                toAddress: "2:292/854.1",
                subject: subject,
                date: baseDate.addingTimeInterval(offset),
                dateString: "15 Nov 23  12:00:00",
                body: "Body text",
                kludges: [],
                msgId: "2:292/100 \(UUID().uuidString.prefix(8))",
                replyId: nil,
                isRead: isRead,
                isOutbound: isOutbound,
                isSent: isOutbound
            )
        }

        let inboundNetmail = makeMsg(area: MailStorage.netmailTag, to: "Sysop", subject: "Private hello")
        let outboundNetmail = makeMsg(area: MailStorage.netmailTag, to: "Bob", subject: "Sent out", isOutbound: true)
        let sentFolderNetmail = makeMsg(area: MailStorage.sentNetmailTag, to: "Bob", subject: "In sent folder", isOutbound: true)
        let personalEchoExact = makeMsg(area: "FIDOTEST", to: "Rudi Timmermans", subject: "Exact match")
        let personalEchoCaseAndUnderscore = makeMsg(area: "AFTERSHOCK", to: "rudi_timmermans (2)", subject: "Normalized match")
        let generalEchoAll = makeMsg(area: "FIDOTEST", to: "All", subject: "General broadcast")
        let otherPersonEcho = makeMsg(area: "FIDOTEST", to: "Jane Doe", subject: "For Jane")
        let duplicateEcho = makeMsg(area: MailStorage.duplicateEchomailTag, to: "Rudi Timmermans", subject: "Duplicate copy")
        let outboundEcho = makeMsg(area: "FIDOTEST", to: "Rudi Timmermans", subject: "Outbound echo", isOutbound: true)
        let alreadyReadEcho = makeMsg(area: "FIDOTEST", to: "Rudi Timmermans", subject: "Already read", isRead: true)

        let allMessages = [
            inboundNetmail,
            outboundNetmail,
            sentFolderNetmail,
            personalEchoExact,
            personalEchoCaseAndUnderscore,
            generalEchoAll,
            otherPersonEcho,
            duplicateEcho,
            outboundEcho,
            alreadyReadEcho
        ]

        // Default mode: Netmail ON, Echomail = personal ("Addressed to Me")
        let personalPrefs = MailNotificationPreferences(
            notifyNetmail: true,
            notifyEchomailMode: "personal",
            sysopName: "Rudi Timmermans"
        )
        let filteredPersonal = MailNotificationManager.filterNotifiableMessages(allMessages, preferences: personalPrefs)
        XCTAssertEqual(filteredPersonal.netmail.map { $0.subject }, ["Private hello"])
        XCTAssertEqual(filteredPersonal.echomail.map { $0.subject }, ["Exact match", "Normalized match"])

        // Mode = "all": all inbound non-duplicate unread echomail messages match
        let allEchoPrefs = MailNotificationPreferences(
            notifyNetmail: true,
            notifyEchomailMode: "all",
            sysopName: "Rudi Timmermans"
        )
        let filteredAll = MailNotificationManager.filterNotifiableMessages(allMessages, preferences: allEchoPrefs)
        XCTAssertEqual(filteredAll.netmail.count, 1)
        XCTAssertEqual(filteredAll.echomail.count, 4)

        // Netmail disabled, Echomail personal enabled
        let echoOnlyPrefs = MailNotificationPreferences(
            notifyNetmail: false,
            notifyEchomailMode: "personal",
            sysopName: "Rudi Timmermans"
        )
        let filteredEchoOnly = MailNotificationManager.filterNotifiableMessages(allMessages, preferences: echoOnlyPrefs)
        XCTAssertTrue(filteredEchoOnly.netmail.isEmpty)
        XCTAssertEqual(filteredEchoOnly.echomail.count, 2)

        // Both disabled -> nothing notified
        let disabledPrefs = MailNotificationPreferences(
            notifyNetmail: false,
            notifyEchomailMode: "off",
            sysopName: "Rudi Timmermans"
        )
        let filteredDisabled = MailNotificationManager.filterNotifiableMessages(allMessages, preferences: disabledPrefs)
        XCTAssertTrue(filteredDisabled.netmail.isEmpty)
        XCTAssertTrue(filteredDisabled.echomail.isEmpty)

        // Empty sysopName in personal mode must not falsely match echomails
        let emptySysopPrefs = MailNotificationPreferences(
            notifyNetmail: true,
            notifyEchomailMode: "personal",
            sysopName: "   "
        )
        let filteredEmptySysop = MailNotificationManager.filterNotifiableMessages(allMessages, preferences: emptySysopPrefs)
        XCTAssertEqual(filteredEmptySysop.netmail.count, 1)
        XCTAssertTrue(filteredEmptySysop.echomail.isEmpty)
    }

    func testNotificationPayloadFormattingAndTargetParsing() {
        let t1 = Date(timeIntervalSince1970: 1_700_200_000)
        let t2 = Date(timeIntervalSince1970: 1_700_200_100)

        let net1 = StoredMessage(
            id: "net-1",
            areaTag: MailStorage.netmailTag,
            fromName: "Bob",
            toName: "Rudi Timmermans",
            fromAddress: "2:292/100",
            toAddress: "2:292/854.1",
            subject: "Welcome to FidoNet",
            date: t1,
            dateString: "15 Nov 23  12:00:00",
            body: "Hi Rudi",
            kludges: [],
            msgId: "2:292/100 00000001",
            replyId: nil
        )
        let echo1 = StoredMessage(
            id: "echo-1",
            areaTag: "FIDOTEST",
            fromName: "Alice",
            toName: "Rudi Timmermans",
            fromAddress: "2:292/200",
            toAddress: "2:292/854.1",
            subject: "Testing AfterShock",
            date: t1,
            dateString: "15 Nov 23  12:00:00",
            body: "Echo body",
            kludges: [],
            msgId: "2:292/200 00000001",
            replyId: nil
        )
        let echo2 = StoredMessage(
            id: "echo-2",
            areaTag: "AFTERSHOCK",
            fromName: "Charlie",
            toName: "Rudi Timmermans",
            fromAddress: "2:292/300",
            toAddress: "2:292/854.1",
            subject: "Release feedback",
            date: t2,
            dateString: "15 Nov 23  12:01:40",
            body: "Echo body 2",
            kludges: [],
            msgId: "2:292/300 00000002",
            replyId: nil
        )

        // Single Netmail + Single Echomail produce two distinct deep-linkable notifications
        let singlePayloads = MailNotificationManager.buildPayloads(
            netmail: [net1],
            echomail: [echo1],
            badgeCount: 2
        )
        XCTAssertEqual(singlePayloads.count, 2)
        XCTAssertEqual(singlePayloads[0].subtitle, "Bob (2:292/100)")
        XCTAssertEqual(singlePayloads[0].body, "Welcome to FidoNet")
        XCTAssertEqual(singlePayloads[0].badgeCount, 2)
        XCTAssertEqual(
            MailNotificationTarget(userInfo: singlePayloads[0].userInfo),
            .netmail(messageId: "net-1")
        )

        XCTAssertEqual(singlePayloads[1].subtitle, "Alice (2:292/200)")
        XCTAssertEqual(singlePayloads[1].body, "Testing AfterShock")
        XCTAssertEqual(
            MailNotificationTarget(userInfo: singlePayloads[1].userInfo),
            .echomail(areaTag: "FIDOTEST", messageId: "echo-1")
        )

        // Multiple Echomails across multiple areas produce a summary targeting Echoes list
        let multiAreaPayloads = MailNotificationManager.buildPayloads(
            netmail: [],
            echomail: [echo1, echo2],
            badgeCount: 2
        )
        XCTAssertEqual(multiAreaPayloads.count, 1)
        XCTAssertEqual(multiAreaPayloads[0].subtitle, "AFTERSHOCK, FIDOTEST")
        XCTAssertEqual(multiAreaPayloads[0].body, "Charlie: Release feedback")
        XCTAssertEqual(
            MailNotificationTarget(userInfo: multiAreaPayloads[0].userInfo),
            .echomail(areaTag: nil, messageId: nil)
        )
    }

    func testPacketProcessorTriggersNotificationsOnlyForNewNonDuplicateMessages() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Belgium"
        settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1")]
        settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854")
        settings.uplinkInetAddress = "boss.example.org"
        settings.notifyNetmailEnabled = true
        settings.notifyEchomailMode = "personal"

        let orig = try FTNAddress(address: "2:292/100")
        let dest = try FTNAddress(address: "2:292/854.1")
        let now = Date(timeIntervalSince1970: 1_700_300_000)

        let netmailPacked = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            attributes: [.private],
            cost: 0,
            dateString: FidoPacket.formatFTS1Date(now),
            date: now,
            toName: "Rudi Timmermans",
            fromName: "Alice",
            subject: "Direct Netmail",
            areaTag: nil,
            body: "Hello via Netmail",
            kludges: ["MSGID: 2:292/100 11110001"],
            msgId: "2:292/100 11110001",
            replyId: nil,
            charset: .utf8
        )
        let personalEchoPacked = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            attributes: [],
            cost: 0,
            dateString: FidoPacket.formatFTS1Date(now),
            date: now,
            toName: "Rudi Timmermans",
            fromName: "Bob",
            subject: "Echo Reply For You",
            areaTag: "FIDOTEST",
            body: "Hey Rudi!",
            kludges: ["MSGID: 2:292/100 11110002"],
            msgId: "2:292/100 11110002",
            replyId: nil,
            charset: .utf8
        )
        let generalEchoPacked = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            attributes: [],
            cost: 0,
            dateString: FidoPacket.formatFTS1Date(now),
            date: now,
            toName: "All",
            fromName: "Charlie",
            subject: "General Echo Post",
            areaTag: "FIDOTEST",
            body: "Hello everyone",
            kludges: ["MSGID: 2:292/100 11110003"],
            msgId: "2:292/100 11110003",
            replyId: nil,
            charset: .utf8
        )

        let packet = FidoPacket(
            header: FidoPacketHeader(origAddress: orig, destAddress: dest, date: now),
            messages: [netmailPacked, personalEchoPacked, generalEchoPacked]
        )
        let packetData = packet.serialize(codepage: .utf8)

        var receivedBatches: [[StoredMessage]] = []
        let processor = PacketProcessor(storage: storage, logger: { _ in }) { messages, _ in
            receivedBatches.append(messages)
        }

        // First toss: 3 messages inserted, handler fires once; filtering picks Netmail + personal Echomail only
        _ = try storage.saveInboundFile(data: packetData, filename: "inbound1.pkt")
        let firstSummary = processor.processInboundDirectory(settings: settings)
        XCTAssertEqual(firstSummary.messagesTossed, 3)
        XCTAssertEqual(firstSummary.tossedMessages.count, 3)
        XCTAssertEqual(receivedBatches.count, 1)

        let prefs = MailNotificationPreferences.resolve(settings: settings)
        let filtered = MailNotificationManager.filterNotifiableMessages(receivedBatches[0], preferences: prefs)
        XCTAssertEqual(filtered.netmail.map { $0.subject }, ["Direct Netmail"])
        XCTAssertEqual(filtered.echomail.map { $0.subject }, ["Echo Reply For You"])

        // Badge count in personal mode should be 2 (1 unread Netmail + 1 unread personal Echomail, ignoring "All")
        XCTAssertEqual(MailNotificationManager.computeBadgeCount(storage: storage, preferences: prefs), 2)

        // Marking the Netmail read drops the badge count to 1
        let storedNetmail = storage.getMessages(inArea: MailStorage.netmailTag).first!
        storage.markMessageRead(id: storedNetmail.id, inArea: MailStorage.netmailTag)
        XCTAssertEqual(MailNotificationManager.computeBadgeCount(storage: storage, preferences: prefs), 1)

        // Second toss of the exact same packet: all duplicates -> notification handler must NOT fire again
        _ = try storage.saveInboundFile(data: packetData, filename: "inbound2.pkt")
        let secondSummary = processor.processInboundDirectory(settings: settings)
        XCTAssertEqual(secondSummary.messagesTossed, 0)
        XCTAssertTrue(secondSummary.tossedMessages.isEmpty)
        XCTAssertEqual(receivedBatches.count, 1)
    }

    func testNotificationSettingsPersistenceAndDefaults() throws {
        let suiteName = "AftershockNotifySettingsTest_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Defaults must enable Netmail and personal Echomail notifications out of the box
        let initialRaw = SettingsHelper.loadRawSettings(from: defaults)
        XCTAssertTrue(initialRaw.notifyNetmailEnabled)
        XCTAssertEqual(initialRaw.notifyEchomailMode, "personal")

        // Immediate persistence updates UserDefaults cleanly
        SettingsHelper.persistNotificationPreferences(
            notifyNetmail: false,
            notifyEchomailMode: "all",
            to: defaults
        )
        let updatedRaw = SettingsHelper.loadRawSettings(from: defaults)
        XCTAssertFalse(updatedRaw.notifyNetmailEnabled)
        XCTAssertEqual(updatedRaw.notifyEchomailMode, "all")

        // Invalid echomail mode falls back to "personal"
        SettingsHelper.persistNotificationPreferences(
            notifyNetmail: true,
            notifyEchomailMode: "invalid_value",
            to: defaults
        )
        let fallbackRaw = SettingsHelper.loadRawSettings(from: defaults)
        XCTAssertTrue(fallbackRaw.notifyNetmailEnabled)
        XCTAssertEqual(fallbackRaw.notifyEchomailMode, "personal")
    }

    // MARK: - TZUTC Timezone Conversion & Received Date Tests

    func testTZUTCKludgeParsingVariants() {
        XCTAssertEqual(FidoPacket.parseTZUTC("0100")?.secondsFromGMT(), 3600)
        XCTAssertEqual(FidoPacket.parseTZUTC("+0200")?.secondsFromGMT(), 7200)
        XCTAssertEqual(FidoPacket.parseTZUTC("-0500")?.secondsFromGMT(), -18000)
        XCTAssertEqual(FidoPacket.parseTZUTC("-0800")?.secondsFromGMT(), -28800)
        XCTAssertEqual(FidoPacket.parseTZUTC("0000")?.secondsFromGMT(), 0)
        XCTAssertEqual(FidoPacket.parseTZUTC("-0000")?.secondsFromGMT(), 0)
        XCTAssertEqual(FidoPacket.parseTZUTC("-0330")?.secondsFromGMT(), -12600)
        XCTAssertEqual(FidoPacket.parseTZUTC("0530")?.secondsFromGMT(), 19800)
        XCTAssertEqual(FidoPacket.parseTZUTC("-05:00")?.secondsFromGMT(), -18000)
        XCTAssertEqual(FidoPacket.parseTZUTC("+05:30")?.secondsFromGMT(), 19800)
        XCTAssertEqual(FidoPacket.parseTZUTC("-500")?.secondsFromGMT(), -18000)
        XCTAssertEqual(FidoPacket.parseTZUTC("-0500 (EST)")?.secondsFromGMT(), -18000)
        XCTAssertEqual(FidoPacket.parseTZUTC("0")?.secondsFromGMT(), 0)
        XCTAssertEqual(FidoPacket.parseTZUTC("-5")?.secondsFromGMT(), -18000)

        XCTAssertNil(FidoPacket.parseTZUTC(""))
        XCTAssertNil(FidoPacket.parseTZUTC("UTC"))
        XCTAssertNil(FidoPacket.parseTZUTC("9999"))
        XCTAssertNil(FidoPacket.parseTZUTC("-1500"))
        XCTAssertNil(FidoPacket.parseTZUTC("+1500"))
        XCTAssertNil(FidoPacket.parseTZUTC("0160"))
        XCTAssertNil(FidoPacket.parseTZUTC("-05:99"))
        XCTAssertNil(FidoPacket.parseTZUTC("12:34:56"))

        XCTAssertEqual(
            FidoPacket.parseTZUTC(fromKludges: ["MSGID: 1:123/456 00000001", "TZUTC: -0500"])?.secondsFromGMT(),
            -18000
        )
        XCTAssertEqual(
            FidoPacket.parseTZUTC(fromKludges: ["\u{01}TZUTC: 0100"])?.secondsFromGMT(),
            3600
        )
        XCTAssertEqual(
            FidoPacket.parseTZUTC(fromKludges: ["TZUTCINFO: ignored", "tzutc: -0800"])?.secondsFromGMT(),
            -28800
        )
        XCTAssertNil(FidoPacket.parseTZUTC(fromKludges: ["TZUTCINFO: -0500", "PID: GoldED"]))
    }

    func testInboundEchomailFromUSAWithTZUTCAndReceivedDate() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        let processor = PacketProcessor(storage: storage, logger: { _ in })

        let usOrig = try FTNAddress(address: "1:123/456")
        let euOrig = try FTNAddress(address: "2:292/854")
        let dest = try FTNAddress(address: "2:292/854.1")

        // US author writes at 29 Dec 26 21:00:00 EST (-0500) -> 30 Dec 26 02:00:00 UTC -> 30 Dec 26 03:00:00 CET
        let usMessage = FidoPackedMessage(
            origAddress: usOrig,
            destAddress: dest,
            dateString: "29 Dec 26  21:00:00",
            toName: "All",
            fromName: "US Sysop",
            subject: "Evening from USA",
            areaTag: "FIDOTEST",
            body: "Hello from New York!",
            kludges: ["MSGID: 1:123/456 aaaa0001", "TZUTC: -0500"],
            msgId: "1:123/456 aaaa0001",
            charset: .utf8
        )

        // European author writes earlier at 30 Dec 26 01:00:00 CET (0100) -> 30 Dec 26 00:00:00 UTC
        let euMessage = FidoPackedMessage(
            origAddress: euOrig,
            destAddress: dest,
            dateString: "30 Dec 26  01:00:00",
            toName: "All",
            fromName: "EU Sysop",
            subject: "Night from Belgium",
            areaTag: "FIDOTEST",
            body: "Hello from Brussels!",
            kludges: ["MSGID: 2:292/854 bbbb0002", "TZUTC: 0100"],
            msgId: "2:292/854 bbbb0002",
            charset: .utf8
        )

        let packetData = FidoPacket(
            header: FidoPacketHeader(origAddress: euOrig, destAddress: dest),
            messages: [euMessage, usMessage]
        ).serialize(codepage: .utf8)

        let beforeToss = Date()
        _ = try storage.saveInboundFile(data: packetData, filename: "us_tzutc.pkt")
        let summary = processor.processInboundDirectory(settings: nil)
        let afterToss = Date()
        XCTAssertEqual(summary.messagesTossed, 2)

        let stored = storage.getMessages(inArea: "FIDOTEST")
        XCTAssertEqual(stored.count, 2)

        // US message (02:00 UTC) is 2 hours newer than EU message (00:00 UTC), so it must sort first
        XCTAssertEqual(stored[0].subject, "Evening from USA")
        XCTAssertEqual(stored[1].subject, "Night from Belgium")

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let expectedUSDate = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 2, minute: 0, second: 0))!
        let expectedEUDate = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 0, minute: 0, second: 0))!

        XCTAssertEqual(stored[0].date.timeIntervalSince1970, expectedUSDate.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(stored[1].date.timeIntervalSince1970, expectedEUDate.timeIntervalSince1970, accuracy: 1.0)

        // In Belgium (CET, UTC+1), the US message written at 21:00 EST on Dec 29 is Dec 30 03:00 (today)
        var cetCal = Calendar(identifier: .gregorian)
        cetCal.timeZone = TimeZone(secondsFromGMT: 3600)!
        let usCompsCET = cetCal.dateComponents([.year, .month, .day, .hour, .minute], from: stored[0].date)
        XCTAssertEqual(usCompsCET.year, 2026)
        XCTAssertEqual(usCompsCET.month, 12)
        XCTAssertEqual(usCompsCET.day, 30)
        XCTAssertEqual(usCompsCET.hour, 3)
        XCTAssertEqual(usCompsCET.minute, 0)

        // Arrival timestamp (receivedDate) must be recorded when tossed
        let receivedDate = try XCTUnwrap(stored[0].receivedDate)
        XCTAssertGreaterThanOrEqual(receivedDate.timeIntervalSince1970, beforeToss.timeIntervalSince1970 - 1.0)
        XCTAssertLessThanOrEqual(receivedDate.timeIntervalSince1970, afterToss.timeIntervalSince1970 + 1.0)

        // Tossing the same packet again preserves receivedDate on duplicate copies
        _ = try storage.saveInboundFile(data: packetData, filename: "us_tzutc_dup.pkt")
        _ = processor.processInboundDirectory(settings: nil)
        let dupes = storage.getMessages(inArea: MailStorage.duplicateEchomailTag)
        XCTAssertEqual(dupes.count, 2)
        XCTAssertNotNil(dupes.first?.receivedDate)
    }

    func testLegacyStoredMessagesNormalizedWithTZUTCOnReload() throws {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

        // Simulate a legacy stored US echomail parsed without TZUTC in CET (stored 6 hours too early)
        let wrongLegacyDate = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 20, minute: 0, second: 0))!
        let expectedCorrectedDate = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 2, minute: 0, second: 0))!

        let initialStorage = MailStorage(rootDirectory: tempRoot)
        let legacyMsg = StoredMessage(
            areaTag: "FIDOTEST",
            fromName: "US Sysop",
            toName: "All",
            fromAddress: "1:123/456",
            toAddress: "2:292/854.1",
            subject: "Legacy US Message",
            date: wrongLegacyDate,
            dateString: "29 Dec 26  21:00:00",
            receivedDate: nil,
            body: "Written before TZUTC fix",
            kludges: ["MSGID: 1:123/456 cccc0003", "TZUTC: -0500"],
            msgId: "1:123/456 cccc0003",
            replyId: nil
        )
        _ = initialStorage.addMessages([legacyMsg])

        // Re-open MailStorage from disk: legacy stored message date must be normalized using TZUTC
        let reloadedStorage = MailStorage(rootDirectory: tempRoot)
        let loaded = reloadedStorage.getMessages(inArea: "FIDOTEST")
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].date.timeIntervalSince1970, expectedCorrectedDate.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertNil(loaded[0].receivedDate)
        reloadedStorage.flushPendingWrites()
    }

    func testInboundEchomailAndNetmailSortedByReceivedDateNewestFirst() throws {
        var cetCal = Calendar(identifier: .gregorian)
        cetCal.timeZone = TimeZone(secondsFromGMT: 3600)!

        let t1613 = cetCal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 16, minute: 13, second: 0))!
        let t1650 = cetCal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 16, minute: 50, second: 0))!
        let t1700 = cetCal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 17, minute: 0, second: 0))!
        let t1711 = cetCal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 17, minute: 11, second: 0))!
        let t1752 = cetCal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 17, minute: 52, second: 0))!

        // 1. Newly received echomail (written 16:13, received 17:52) must appear at top ahead of 17:11 outbound message
        let storage = MailStorage(rootDirectory: tempRoot)
        let outboundMsg = StoredMessage(
            areaTag: "AFTERSHOCK",
            fromName: "Rudi Timmermans",
            toName: "August Abolins",
            fromAddress: "2:292/140",
            toAddress: "2:292/854",
            subject: "Outbound 17:11",
            date: t1711,
            dateString: FidoPacket.formatFTS1Date(t1711, timeZone: cetCal.timeZone),
            receivedDate: nil,
            body: "Sent earlier",
            kludges: [],
            msgId: "2:292/140 6b392001",
            replyId: nil,
            isRead: true,
            isOutbound: true,
            isSent: true
        )
        let earlierReceivedMsg = StoredMessage(
            areaTag: "AFTERSHOCK",
            fromName: "Older Sender",
            toName: "All",
            fromAddress: "2:292/100",
            toAddress: "2:292/140",
            subject: "Received 17:00",
            date: t1650,
            dateString: FidoPacket.formatFTS1Date(t1650, timeZone: cetCal.timeZone),
            receivedDate: t1700,
            body: "Arrived at 17:00",
            kludges: ["TZUTC: 0100"],
            msgId: "2:292/100 6b392002",
            replyId: nil
        )
        let laterReceivedOlderWrittenMsg = StoredMessage(
            areaTag: "AFTERSHOCK",
            fromName: "Tolik Vdovichev",
            toName: "Rudi Timmermans",
            fromAddress: "2:385/180",
            toAddress: "2:292/140",
            subject: "Received 17:52 (written 16:13)",
            date: t1613,
            dateString: FidoPacket.formatFTS1Date(t1613, timeZone: cetCal.timeZone),
            receivedDate: t1752,
            body: "Arrived most recently",
            kludges: ["TZUTC: 0100"],
            msgId: "2:385/180 6b392247",
            replyId: nil
        )

        XCTAssertEqual(storage.addMessages([outboundMsg, earlierReceivedMsg, laterReceivedOlderWrittenMsg]), 3)
        let aftershockMsgs = storage.getMessages(inArea: "AFTERSHOCK")
        XCTAssertEqual(aftershockMsgs.map { $0.subject }, [
            "Received 17:52 (written 16:13)",
            "Outbound 17:11",
            "Received 17:00"
        ])
        XCTAssertEqual(storage.getAreas().first(where: { $0.tag == "AFTERSHOCK" })?.lastMessageDate, t1752)

        // 2. Retention pruning by maxMessagesPerArea must keep the most recently received messages
        _ = storage.addMessages(
            [outboundMsg, earlierReceivedMsg, laterReceivedOlderWrittenMsg].map { msg in
                StoredMessage(
                    areaTag: "PRUNE.RECV",
                    fromName: msg.fromName,
                    toName: msg.toName,
                    fromAddress: msg.fromAddress,
                    toAddress: msg.toAddress,
                    subject: msg.subject,
                    date: msg.date,
                    dateString: msg.dateString,
                    receivedDate: msg.receivedDate,
                    body: msg.body,
                    kludges: msg.kludges,
                    msgId: msg.msgId,
                    replyId: msg.replyId,
                    isOutbound: msg.isOutbound,
                    isSent: msg.isSent
                )
            },
            maxMessagesPerArea: 2
        )
        XCTAssertEqual(storage.getMessages(inArea: "PRUNE.RECV").map { $0.subject }, [
            "Received 17:52 (written 16:13)",
            "Outbound 17:11"
        ])

        // 3. Two sequential PacketProcessor tosses put the later-tossed older-written message at index 0
        let processor = PacketProcessor(storage: storage, logger: { _ in })
        let orig = try FTNAddress(address: "2:292/854")
        let dest = try FTNAddress(address: "2:292/140")

        let firstPollNewerWritten = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            dateString: "02 Jan 27  17:11:00",
            toName: "All",
            fromName: "First Poll Sender",
            subject: "Poll 1 Newer Written",
            areaTag: "POLL.ORDER",
            body: "Arrived in poll 1",
            kludges: ["MSGID: 2:292/854 aa000001", "TZUTC: 0100"],
            msgId: "2:292/854 aa000001",
            charset: .utf8
        )
        let pkt1 = FidoPacket(header: FidoPacketHeader(origAddress: orig, destAddress: dest), messages: [firstPollNewerWritten]).serialize(codepage: .utf8)
        _ = try storage.saveInboundFile(data: pkt1, filename: "poll1.pkt")
        XCTAssertEqual(processor.processInboundDirectory(settings: nil).messagesTossed, 1)

        Thread.sleep(forTimeInterval: 0.02)

        let secondPollOlderWritten = FidoPackedMessage(
            origAddress: orig,
            destAddress: dest,
            dateString: "01 Jan 27  14:21:00",
            toName: "All",
            fromName: "Second Poll Sender",
            subject: "Poll 2 Older Written",
            areaTag: "POLL.ORDER",
            body: "Arrived in poll 2",
            kludges: ["MSGID: 2:292/854 aa000002", "TZUTC: -0500"],
            msgId: "2:292/854 aa000002",
            charset: .utf8
        )
        let pkt2 = FidoPacket(header: FidoPacketHeader(origAddress: orig, destAddress: dest), messages: [secondPollOlderWritten]).serialize(codepage: .utf8)
        _ = try storage.saveInboundFile(data: pkt2, filename: "poll2.pkt")
        XCTAssertEqual(processor.processInboundDirectory(settings: nil).messagesTossed, 1)

        XCTAssertEqual(storage.getMessages(inArea: "POLL.ORDER").map { $0.subject }, [
            "Poll 2 Older Written",
            "Poll 1 Newer Written"
        ])

        // 4. Reloading legacy on-disk JSON sorted by written date automatically re-sorts by receivedDate
        let legacyArea = "LEGACY.RECEIVED"
        let legacyHash = FidoCrypto.encodeHex(FidoCrypto.md5(Data(legacyArea.utf8)))
        let legacyURL = storage.msgbaseDirectory.appendingPathComponent("area_\(legacyHash).json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let legacyOrderPayload = try encoder.encode([
            StoredMessage(
                areaTag: legacyArea,
                fromName: "Rudi",
                toName: "All",
                fromAddress: "2:292/140",
                toAddress: "2:292/854",
                subject: "Written 17:11",
                date: t1711,
                dateString: "02 Jan 27  17:11:00",
                receivedDate: nil,
                body: "First on disk",
                kludges: [],
                msgId: "2:292/140 leg00001",
                replyId: nil,
                isRead: true,
                isOutbound: true,
                isSent: true
            ),
            StoredMessage(
                areaTag: legacyArea,
                fromName: "Tolik",
                toName: "Rudi",
                fromAddress: "2:385/180",
                toAddress: "2:292/140",
                subject: "Received 17:52",
                date: t1613,
                dateString: "02 Jan 27  16:13:00",
                receivedDate: t1752,
                body: "Second on disk",
                kludges: ["TZUTC: 0100"],
                msgId: "2:385/180 leg00002",
                replyId: nil
            )
        ])
        try legacyOrderPayload.write(to: legacyURL, options: .atomic)

        let reopened = MailStorage(rootDirectory: tempRoot)
        XCTAssertEqual(reopened.getMessages(inArea: legacyArea).map { $0.subject }, [
            "Received 17:52",
            "Written 17:11"
        ])
        reopened.flushPendingWrites()

        // 5. Single-digit FTS-0001 day strings parse cleanly
        let parsedSingleDigit = try XCTUnwrap(FidoPacket.parseFTS1Date(" 2 Jan 27  16:13:00", timeZone: cetCal.timeZone))
        XCTAssertEqual(parsedSingleDigit.timeIntervalSince1970, t1613.timeIntervalSince1970, accuracy: 1.0)
    }

    // MARK: - Console, Binkp & Tosser Log Localization Tests

    func testBinkpAndTosserLogLocalizationAcrossSupportedLanguages() throws {
        let appBundle = Bundle(for: BinkpClient.self)
        let requiredNoArgKeys = [
            "Poll/toss already in progress",
            "Cancelling Binkp session...",
            "Binkp: IPv6 disabled (IPv4 only)",
            "Binkp: TCP connection established",
            "Binkp: authenticating via CRAM-MD5",
            "Binkp: authenticating (unprotected)",
            "Binkp: authenticating (plain password)",
            "Binkp: authenticated (ok)",
            "No local FidoNet address configured",
            "Connection timed out",
            "Remote host closed the connection",
            "Poll cancelled by user",
            "unable to establish TCP connection",
            "IPv6 connections are disabled in Settings",
            "timed out",
            "Invalid frame header",
            "Unknown or empty Binkp command frame",
            "Enable IPv6 Connections",
            "Tosser: no files in inbound queue",
            "Invalid or corrupt ZIP mail bundle",
            "ZIP mail bundle is truncated",
            "Packet file is shorter than the 58-byte FTS-0001 header",
            "Scheduler: running background scheduled poll",
            "Scheduler: background poll expired by iOS",
            "Notifications: skipped alert (disabled in iOS Settings)"
        ]

        let formattedChecks: [(key: String, args: [CVarArg])] = [
            ("Ready: Node %@ -> Boss %@ (%@:%d)", ["2:292/854.1", "2:292/854", "boss.example.org", 24554]),
            ("Settings saved: Node %@ -> Boss %@ (%@:%d)", ["2:292/854.1", "2:292/854", "boss.example.org", 24554]),
            ("Settings error: %@", ["Missing node"]),
            ("Poll failed: %@", ["Timed out"]),
            ("Binkp: connecting to %@:%d (boss %@)...", ["boss.example.org", 24554, "2:292/854"]),
            ("Binkp: sending ADR %@", ["2:292/854.1@fidonet"]),
            ("Binkp: remote ADR: %@", ["2:292/854@fidonet"]),
            ("Binkp: remote SYS: %@", ["Mock BBS"]),
            ("Binkp: remote ZYZ: %@", ["Sysop"]),
            ("Binkp: remote LOC: %@", ["Belgium"]),
            ("Binkp: remote VER: %@", ["binkd/1.1"]),
            ("Binkp: remote OPT: %@", ["CRAM-MD5-00"]),
            ("Binkp: remote NUL: %@", ["TIME"]),
            ("Binkp: ignoring pre-ADR frame %@", ["M_NUL"]),
            ("Binkp: authenticated (%@)", ["secure"]),
            ("Binkp: warning — expected boss %@, remote presented %@", ["2:292/854", "2:292/100"]),
            ("Binkp: sending %@ (%lld bytes)", ["out.pkt", Int64(512)]),
            ("Binkp: ignoring malformed M_FILE: %@", ["bad"]),
            ("Binkp: receiving %@ (%lld bytes)", ["in.pkt", Int64(256)]),
            ("Binkp: received %@ (%lld bytes)", ["in.pkt", Int64(256)]),
            ("Binkp: ignoring unexpected data frame (%d bytes) with no active M_FILE", [32]),
            ("Binkp: boss confirmed receipt (M_GOT) of %@", ["out.pkt"]),
            ("Binkp: boss skipped %@ (%@); keeping in outbox", ["out.pkt", "busy"]),
            ("Binkp: boss requested %@ from offset %d", ["out.pkt", 128]),
            ("Binkp: ignoring frame %@", ["M_EOB"]),
            ("Binkp: session complete in %.1fs (sent: %d file(s) / %lld B, recv: %d file(s) / %lld B)", [1.5, 1, Int64(512), 2, Int64(1024)]),
            ("Remote error (M_ERR): %@", ["Denied"]),
            ("Remote busy (M_BSY): %@", ["Wait"]),
            ("Authentication failed: %@", ["Bad pwd"]),
            ("Unexpected Binkp frame: %@", ["M_EOB"]),
            ("File error: %@", ["I/O"]),
            ("Temporary file handle already closed for %@", ["in.pkt"]),
            ("Cannot open temporary file for %@", ["in.pkt"]),
            ("Cannot resolve host '%@': %@", ["boss.example.org", "NXDOMAIN"]),
            ("Failed to connect to %@:%d — %@", ["boss.example.org", 24554, "Refused"]),
            ("Binkp protocol error: %@", ["Bad frame"]),
            ("Socket I/O error: %@", ["Broken pipe"]),
            ("Tosser: scanning %d inbound file(s)...", [3]),
            ("Tosser: failed to read %@", ["bad.pkt"]),
            ("Tosser: saved non-packet file %@ to files/", ["file.tic"]),
            ("Tosser done: %d pkt(s), %d msg(s) tossed, %d dupe(s), %d bad", [2, 10, 1, 0]),
            ("Imported %@ (%d bytes)", ["in.pkt", 256]),
            ("Tosser: unpacked bundle %@ (%d entry/entries)", ["0000fffe.mo0", 2]),
            ("Tosser: skipping non-pkt entry %@ in %@", ["readme.txt", "0000fffe.mo0"]),
            ("Tosser: bundle error in %@: %@", ["0000fffe.mo0", "Corrupt"]),
            ("Tosser: %@ from %@ (%d msg)", ["0000fffe.mo0:a.pkt", "2:292/854", 5]),
            ("Tosser: invalid packet %@: %@", ["bad.pkt", "Truncated"]),
            ("Packed outbound %@ -> %@ (%d bytes)", ["Netmail", "12345678.pkt", 300]),
            ("Unsupported ZIP compression method: %d", [9]),
            ("Failed to decompress entry '%@'", ["a.pkt"]),
            ("CRC-32 checksum mismatch for entry '%@'", ["a.pkt"]),
            ("Unsupported FidoNet packet version: %d", [3]),
            ("Malformed packed message header at offset %d", [58]),
            ("Unexpected end of packet while reading message at offset %d", [100]),
            ("Scheduler: background refresh scheduling skipped (%@)", ["Denied"]),
            ("Scheduler: skipped scheduled poll (%@) because another poll is active", ["08:00"]),
            ("Scheduler: starting scheduled poll (%@)", ["08:00"]),
            ("Notifications: authorization error (%@)", ["Denied"]),
            ("Notifications: failed to schedule alert (%@)", ["Error"]),
            ("%d Netmail", [2]),
            ("%d Echomail", [4]),
            ("Notifications: delivered alert for %@", ["2 Netmail"]),
            ("Nodelist: downloading latest nodelist from %@…", ["https://nodelist.fidonet.cc"]),
            ("Nodelist: updated %@ (%d nodes)", ["nodelist.360", 1200]),
            ("Nodelist: update failed — %@", ["Timeout"]),
            ("Manual cleanup: removed %d old Echomail message(s)", [5]),
            ("Manual cleanup: removed %d old Netmail message(s)", [3]),
            ("Monthly cleanup: removed %d old Echomail message(s)", [12]),
            ("Monthly cleanup: removed %d old Netmail message(s)", [4])
        ]

        var tables: [String: [String: String]] = [:]
        for lang in ["en", "nl", "ru"] {
            let lprojPath = try XCTUnwrap(appBundle.path(forResource: lang, ofType: "lproj"), "Missing \(lang).lproj")
            let stringsPath = (lprojPath as NSString).appendingPathComponent("Localizable.strings")
            let dict = try XCTUnwrap(NSDictionary(contentsOfFile: stringsPath) as? [String: String], "Unable to load \(lang) Localizable.strings")
            tables[lang] = dict

            for key in requiredNoArgKeys {
                let value = dict[key]
                XCTAssertNotNil(value, "Missing key '\(key)' in \(lang).lproj")
                XCTAssertFalse((value ?? "").isEmpty, "Empty value for '\(key)' in \(lang).lproj")
            }

            for item in formattedChecks {
                let template = try XCTUnwrap(dict[item.key], "Missing format key '\(item.key)' in \(lang).lproj")
                let formatted = String(format: template, arguments: item.args)
                XCTAssertFalse(formatted.isEmpty, "Formatted output empty for '\(item.key)' in \(lang).lproj")
            }
        }

        // Dutch and Russian translations must actually differ from English for user-facing Binkp & Tosser logs
        let enTable = try XCTUnwrap(tables["en"])
        let nlTable = try XCTUnwrap(tables["nl"])
        let ruTable = try XCTUnwrap(tables["ru"])
        let translatedSampleKeys = [
            "Enable IPv6 Connections",
            "Binkp: IPv6 disabled (IPv4 only)",
            "IPv6 connections are disabled in Settings",
            "Binkp: TCP connection established",
            "Binkp: authenticating via CRAM-MD5",
            "Binkp: session complete in %.1fs (sent: %d file(s) / %lld B, recv: %d file(s) / %lld B)",
            "Tosser: no files in inbound queue",
            "Tosser: scanning %d inbound file(s)...",
            "Tosser done: %d pkt(s), %d msg(s) tossed, %d dupe(s), %d bad",
            "Manual cleanup: removed %d old Echomail message(s)",
            "Monthly cleanup: removed %d old Netmail message(s)"
        ]
        for key in translatedSampleKeys {
            XCTAssertNotEqual(nlTable[key], enTable[key], "Dutch translation missing for '\(key)'")
            XCTAssertNotEqual(ruTable[key], enTable[key], "Russian translation missing for '\(key)'")
        }

        // Verify live BinkpClient + PacketProcessor logger outputs match NSLocalizedString templates
        let storage = MailStorage(rootDirectory: tempRoot)
        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Belgium"
        settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1@fidonet")]
        settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854@fidonet")
        settings.uplinkInetAddress = "boss.example.org"
        settings.uplinkInetPort = 24554
        settings.useCramMD5 = false

        let mockTransport = MockBinkpTransport(
            initialIncoming: [
                .command(.mNul, "SYS Mock Boss"),
                .command(.mNul, "VER binkd/1.1a binkp/1.1"),
                .command(.mAdr, "2:292/854@fidonet")
            ],
            onWrite: { frame, transport in
                if case .command(.mPwd, _) = frame {
                    transport.enqueueIncoming([
                        .command(.mOk, "secure"),
                        .command(.mEob, "")
                    ])
                }
            }
        )

        var binkpLogs: [String] = []
        let client = BinkpClient(settings: settings, storage: storage, transport: mockTransport) { line in
            binkpLogs.append(line)
        }
        _ = try client.poll()

        XCTAssertTrue(binkpLogs.contains(NSLocalizedString("Binkp: TCP connection established", comment: "")))
        XCTAssertTrue(binkpLogs.contains(String(
            format: NSLocalizedString("Binkp: remote SYS: %@", comment: ""),
            "Mock Boss"
        )))

        var tosserLogs: [String] = []
        let processor = PacketProcessor(storage: storage) { line in
            tosserLogs.append(line)
        }
        _ = processor.processInboundDirectory(settings: settings)
        XCTAssertTrue(tosserLogs.contains(NSLocalizedString("Tosser: no files in inbound queue", comment: "")))
    }

    // MARK: - v2.4 Stability & Sanitization Regression Tests

    func testMailStorageSanitizesWindowsBackslashAndTraversalFilenames() throws {
        let storage = MailStorage(rootDirectory: tempRoot)

        let inboundURL = try storage.saveInboundFile(
            data: Data("pkt".utf8),
            filename: "..\\..\\evil\\inbound.pkt"
        )
        XCTAssertEqual(inboundURL.lastPathComponent, "inbound.pkt")
        XCTAssertEqual(
            inboundURL.deletingLastPathComponent().standardizedFileURL,
            storage.inboundDirectory.standardizedFileURL
        )

        let outboundURL = try storage.writeOutboundFile(
            data: Data("out".utf8),
            filename: "..\\dir\\0001.pkt"
        )
        XCTAssertEqual(outboundURL.lastPathComponent, "0001.pkt")
        XCTAssertEqual(
            outboundURL.deletingLastPathComponent().standardizedFileURL,
            storage.outboundDirectory.standardizedFileURL
        )

        let dotdotURL = try storage.saveInboundFile(data: Data("dot".utf8), filename: "..")
        XCTAssertEqual(dotdotURL.lastPathComponent, "unnamed.pkt")
    }

    func testZipBundleExtractorSkipsBackslashDirectoryAndNormalizesTraversal() throws {
        let zipData = ZipBundleExtractor.createStoredZip(entries: [
            ZipBundleEntry(filename: "subdir\\", data: Data()),
            ZipBundleEntry(filename: "..\\..\\arc\\00010001.pkt", data: Data("PKTDATA".utf8))
        ])

        let entries = try ZipBundleExtractor.extract(data: zipData)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.filename, "00010001.pkt")
        XCTAssertEqual(entries.first?.data, Data("PKTDATA".utf8))
    }

    func testPacketProcessorAndSettingsHelperSanitizeNewlinesInTearlineAndOrigin() throws {
        let tear = PacketProcessor.formattedTearline(tearlineSetting: "First\r\nSecond\nThird")
        XCTAssertEqual(tear, "--- First Second Third")
        XCTAssertFalse(tear.contains("\r"))
        XCTAssertFalse(tear.contains("\n"))

        let addr = try FTNAddress(address: "2:292/854.1")
        let origin = PacketProcessor.formattedOriginLine(
            originSetting: "My\nBBS\rOrigin",
            stationName: "Ignored",
            address: addr
        )
        XCTAssertEqual(origin, " * Origin: My BBS Origin (2:292/854.1)")

        var raw = SettingsHelper.RawSettings.defaults()
        raw.sysopName = "Rudi"
        raw.stationName = "Point"
        raw.location = "Belgium"
        raw.ftnAddrs = "2:292/854.1"
        raw.uplinkFtnAddr = "2:292/854"
        raw.uplinkInetAddr = "binkd.example.org"
        raw.origin = "Line1\r\nLine2"
        raw.tearline = "Tear\nLine"

        let validated = try SettingsHelper.validate(raw)
        XCTAssertEqual(validated.origin, "Line1 Line2")
        XCTAssertEqual(validated.tearline, "Tear Line")
    }

    func testLoggerRevisionIncrementsAtCapacity() {
        let logger = Logger.instance
        let baseline = logger.snapshotWithRevision()

        for idx in 0..<505 {
            logger.log(message: "v2.4-rev-test-\(idx)")
        }

        let snap1 = logger.snapshotWithRevision()
        XCTAssertEqual(snap1.lines.count, 500)
        XCTAssertEqual(snap1.revision, baseline.revision &+ 505)

        logger.log(message: "v2.4-rev-test-overflow")
        let snap2 = logger.snapshotWithRevision()
        XCTAssertEqual(snap2.lines.count, 500)
        XCTAssertEqual(snap2.revision, snap1.revision &+ 1)
        XCTAssertEqual(snap2.lines.last?.message, "v2.4-rev-test-overflow")
    }

    func testBinkpTCPSocketRejectsInvalidHostAndPort() {
        let socket = BinkpTCPSocket()

        XCTAssertThrowsError(try socket.connect(host: "   ", port: 24554, timeout: 1)) { error in
            guard case BinkpTransportError.connectionFailed = error else {
                XCTFail("Expected connectionFailed for blank host, got \(error)")
                return
            }
        }

        XCTAssertThrowsError(try socket.connect(host: "localhost", port: 0, timeout: 1)) { error in
            guard case BinkpTransportError.connectionFailed = error else {
                XCTFail("Expected connectionFailed for port 0, got \(error)")
                return
            }
        }

        XCTAssertThrowsError(try socket.connect(host: "localhost", port: 70000, timeout: 1)) { error in
            guard case BinkpTransportError.connectionFailed = error else {
                XCTFail("Expected connectionFailed for port > 65535, got \(error)")
                return
            }
        }
    }

    func testBinkp10EOBPropagatesCancelledErrorDuringFinalPollWait() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Belgium"
        settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1@fidonet")]
        settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854@fidonet")
        settings.uplinkInetAddress = "boss.example.org"
        settings.uplinkInetPort = 24554
        settings.useCramMD5 = false

        let mockTransport = MockBinkpTransport(
            initialIncoming: [
                .command(.mNul, "SYS Mock Boss"),
                .command(.mNul, "VER binkd/1.0"),
                .command(.mAdr, "2:292/854@fidonet")
            ],
            onWrite: { frame, transport in
                if case .command(.mPwd, _) = frame {
                    transport.enqueueIncoming([
                        .command(.mOk, "secure"),
                        .command(.mEob, "")
                    ])
                }
            },
            hasReadableDataHandler: { timeoutMs in
                if timeoutMs > 0 {
                    throw BinkpTransportError.cancelled
                }
                return false
            }
        )

        let client = BinkpClient(settings: settings, storage: storage, transport: mockTransport) { _ in }
        XCTAssertThrowsError(try client.poll()) { error in
            guard case BinkpTransportError.cancelled = error else {
                XCTFail("Expected BinkpTransportError.cancelled, got \(error)")
                return
            }
        }
    }

    func testNodelistDecodePayloadHandlesMalformedGzipSafely() {
        // 18-byte gzip header with FEXTRA flag and xlen overflowing input bounds
        let badExtra = Data([
            0x1F, 0x8B, 0x08, 0x04, 0, 0, 0, 0, 0, 0,
            0xFF, 0x0F, 0, 0, 0, 0, 0, 0
        ])
        XCTAssertNil(NodelistManager.decodePayload(badExtra, suggestedFilename: "nodelist.gz"))

        // 18-byte gzip header with FNAME flag and no NUL terminator
        let unterminatedName = Data([
            0x1F, 0x8B, 0x08, 0x08, 0, 0, 0, 0, 0, 0,
            0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48
        ])
        XCTAssertNil(NodelistManager.decodePayload(unterminatedName, suggestedFilename: "nodelist.gz"))
    }

    // MARK: - IPv6 Binkp Endpoint & Connection Tests

    func testBinkpIPv6EndpointParsingAndSettingsValidation() throws {
        // Bare IPv6 literal
        let bare = try XCTUnwrap(BinkpTCPSocket.parseEndpoint(host: "2001:db8::1", defaultPort: 24554))
        XCTAssertEqual(bare.connectHost, "2001:db8::1")
        XCTAssertEqual(bare.displayHost, "[2001:db8::1]")
        XCTAssertEqual(bare.port, 24554)
        XCTAssertTrue(BinkpTCPSocket.isIPv6Literal("2001:db8::1"))

        // Bracketed IPv6 literal
        let bracketed = try XCTUnwrap(BinkpTCPSocket.parseEndpoint(host: "[2001:db8::1]", defaultPort: 24554))
        XCTAssertEqual(bracketed.connectHost, "2001:db8::1")
        XCTAssertEqual(bracketed.displayHost, "[2001:db8::1]")
        XCTAssertEqual(bracketed.port, 24554)
        XCTAssertTrue(BinkpTCPSocket.isIPv6Literal("[2001:db8::1]"))

        // Bracketed IPv6 with explicit port
        let withPort = try XCTUnwrap(BinkpTCPSocket.parseEndpoint(host: "[2001:db8::1]:24555", defaultPort: 24554))
        XCTAssertEqual(withPort.connectHost, "2001:db8::1")
        XCTAssertEqual(withPort.displayHost, "[2001:db8::1]")
        XCTAssertEqual(withPort.port, 24555)

        // Link-local IPv6 with interface scope ID
        let linkLocal = try XCTUnwrap(BinkpTCPSocket.parseEndpoint(host: "[fe80::1%en0]", defaultPort: 24554))
        XCTAssertEqual(linkLocal.connectHost, "fe80::1%en0")
        XCTAssertEqual(linkLocal.displayHost, "[fe80::1%en0]")
        XCTAssertEqual(linkLocal.port, 24554)

        // Hostname and IPv4 remain unbracketed
        let domain = try XCTUnwrap(BinkpTCPSocket.parseEndpoint(host: "binkd.example.org", defaultPort: 24554))
        XCTAssertEqual(domain.connectHost, "binkd.example.org")
        XCTAssertEqual(domain.displayHost, "binkd.example.org")
        XCTAssertFalse(BinkpTCPSocket.isIPv6Literal("binkd.example.org"))
        XCTAssertFalse(BinkpTCPSocket.isIPv6Literal("127.0.0.1"))

        // Display helper wraps bare IPv6 for host:port logs
        let formatted = BinkpTCPSocket.resolveDisplayEndpoint(host: "::1", port: 24554)
        XCTAssertEqual(formatted.host, "[::1]")
        XCTAssertEqual(formatted.port, 24554)

        // Malformed bracketed / port endpoints must be rejected
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "[]", defaultPort: 24554))
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "[2001:db8::1", defaultPort: 24554))
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "2001:db8::1]", defaultPort: 24554))
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "[localhost]", defaultPort: 24554))
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "[::1]:99999", defaultPort: 24554))
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "binkd.example.org:abc", defaultPort: 24554))

        // SettingsHelper accepts bare and bracketed IPv6 addresses and rejects malformed brackets
        var raw = SettingsHelper.RawSettings.defaults()
        raw.sysopName = "Rudi Timmermans"
        raw.stationName = "AfterShock Point"
        raw.location = "Belgium"
        raw.ftnAddrs = "2:292/854.1"
        raw.uplinkFtnAddr = "2:292/854"

        raw.uplinkInetAddr = "2001:db8::1"
        XCTAssertEqual(try SettingsHelper.validate(raw).uplinkInetAddress, "2001:db8::1")

        raw.uplinkInetAddr = "[2001:db8::1]"
        XCTAssertEqual(try SettingsHelper.validate(raw).uplinkInetAddress, "[2001:db8::1]")

        raw.uplinkInetAddr = "[2001:db8::1"
        XCTAssertThrowsError(try SettingsHelper.validate(raw)) { error in
            XCTAssertEqual(error as? SettingsHelper.SettingsError, .badUplinkInetAddr)
        }
    }

    func testBinkpClientConnectsOverRealIPv6LoopbackSocket() throws {
        #if canImport(Darwin)
        let sockType = SOCK_STREAM
        #else
        let sockType = Int32(SOCK_STREAM.rawValue)
        #endif

        let serverFd = socket(AF_INET6, sockType, 0)
        if serverFd < 0 {
            throw XCTSkip("IPv6 sockets unavailable in this test environment (errno \(errno))")
        }

        var serverClosed = false
        defer {
            if !serverClosed {
                closeSocketFd(serverFd)
            }
        }

        var reuseAddr: Int32 = 1
        _ = setsockopt(serverFd, SOL_SOCKET, SO_REUSEADDR, &reuseAddr, socklen_t(MemoryLayout<Int32>.size))

        var bindAddr = sockaddr_in6()
        #if canImport(Darwin)
        bindAddr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        #endif
        bindAddr.sin6_family = sa_family_t(AF_INET6)
        bindAddr.sin6_port = 0
        XCTAssertEqual(inet_pton(AF_INET6, "::1", &bindAddr.sin6_addr), 1)

        let bindResult = withUnsafePointer(to: &bindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                bindSocketFd(serverFd, saPtr, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        if bindResult != 0 {
            throw XCTSkip("IPv6 loopback ::1 unavailable in this test environment (errno \(errno))")
        }

        XCTAssertEqual(listenSocketFd(serverFd, 4), 0)

        var assignedAddr = sockaddr_in6()
        var assignedLen = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let nameRes = withUnsafeMutablePointer(to: &assignedAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                getsockname(serverFd, saPtr, &assignedLen)
            }
        }
        XCTAssertEqual(nameRes, 0)
        let port = Int(UInt16(bigEndian: assignedAddr.sin6_port))
        XCTAssertGreaterThan(port, 0)

        let serverGroup = DispatchGroup()
        serverGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { serverGroup.leave() }
            for _ in 0..<2 {
                var clientAddr = sockaddr_in6()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in6>.size)
                let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        acceptSocketFd(serverFd, saPtr, &clientLen)
                    }
                }
                guard clientFd >= 0 else { break }
                defer { closeSocketFd(clientFd) }

                guard sendFrameToFd(.command(.mNul, "SYS IPv6 Mock BBS"), fd: clientFd),
                      sendFrameToFd(.command(.mNul, "VER binkd/1.1a binkp/1.1"), fd: clientFd),
                      sendFrameToFd(.command(.mAdr, "2:292/854@fidonet"), fd: clientFd) else {
                    continue
                }

                while let frame = readFrameFromFd(clientFd) {
                    if case .command(.mPwd, _) = frame {
                        _ = sendFrameToFd(.command(.mOk, "secure"), fd: clientFd)
                        _ = sendFrameToFd(.command(.mEob, ""), fd: clientFd)
                    } else if case .command(.mEob, _) = frame {
                        break
                    }
                }
            }
        }

        let storage = MailStorage(rootDirectory: tempRoot)
        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Belgium"
        settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1@fidonet")]
        settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854@fidonet")
        settings.uplinkInetPort = port
        settings.useCramMD5 = false
        settings.connectionTimeout = 5

        // Connect using bare IPv6 literal "::1" and bracketed IPv6 literal "[::1]"
        for configuredHost in ["::1", "[::1]"] {
            settings.uplinkInetAddress = configuredHost
            var logs: [String] = []
            let client = BinkpClient(settings: settings, storage: storage, transport: BinkpTCPSocket()) { line in
                logs.append(line)
            }
            let result = try client.poll()
            XCTAssertEqual(result.remoteSystemName, "IPv6 Mock BBS")
            XCTAssertTrue(result.isSecure)
            XCTAssertTrue(logs.contains { $0.contains("[::1]:\(port)") })
        }

        XCTAssertEqual(serverGroup.wait(timeout: .now() + 5.0), .success)
        closeSocketFd(serverFd)
        serverClosed = true

        // Closed IPv6 port must fail promptly rather than waiting for the full timeout
        let refusedSocket = BinkpTCPSocket()
        let start = Date()
        XCTAssertThrowsError(try refusedSocket.connect(host: "[::1]", port: port, timeout: 10)) { error in
            guard case BinkpTransportError.connectionFailed = error else {
                XCTFail("Expected connectionFailed for closed IPv6 port, got \(error)")
                return
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3.0)
    }

    func testBinkpIPv6SettingPersistenceAndConnectionToggle() throws {
        // 1. Default and persistence (both Bool and Settings.bundle "yes"/"no" strings)
        let suiteName = "AftershockIPv6SettingTest_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(SettingsHelper.RawSettings.defaults().enableIPv6)
        XCTAssertTrue(SettingsHelper.loadRawSettings(from: defaults).enableIPv6)

        var raw = SettingsHelper.RawSettings.defaults()
        raw.sysopName = "Rudi Timmermans"
        raw.stationName = "AfterShock Point"
        raw.location = "Belgium"
        raw.ftnAddrs = "2:292/854.1"
        raw.uplinkFtnAddr = "2:292/854"
        raw.uplinkInetAddr = "binkd.example.org"
        raw.enableIPv6 = false

        let savedDisabled = try SettingsHelper.saveSettings(raw, to: defaults)
        XCTAssertFalse(savedDisabled.enableIPv6)
        XCTAssertFalse(InstanceSettings(savedDisabled).enableIPv6)
        XCTAssertFalse(SettingsHelper.loadRawSettings(from: defaults).enableIPv6)
        XCTAssertFalse(try SettingsHelper.retrieveSettings(from: defaults).enableIPv6)

        defaults.set("yes", forKey: SettingsHelper.Keys.enableIPv6)
        XCTAssertTrue(SettingsHelper.loadRawSettings(from: defaults).enableIPv6)
        defaults.set("no", forKey: SettingsHelper.Keys.enableIPv6)
        XCTAssertFalse(SettingsHelper.loadRawSettings(from: defaults).enableIPv6)

        // 2. Direct IPv6 literal connection fails immediately when IPv6 is disabled
        let expectedDisabledReason = NSLocalizedString("IPv6 connections are disabled in Settings", comment: "")
        let disabledSocket = BinkpTCPSocket(ipv6Enabled: false)
        XCTAssertEqual(disabledSocket.ipv6Enabled, false)
        XCTAssertThrowsError(try disabledSocket.connect(host: "::1", port: 24554, timeout: 5)) { error in
            guard case BinkpTransportError.connectionFailed(let host, let port, let details) = error else {
                XCTFail("Expected connectionFailed when IPv6 disabled, got \(error)")
                return
            }
            XCTAssertEqual(host, "[::1]")
            XCTAssertEqual(port, 24554)
            XCTAssertEqual(details, expectedDisabledReason)
        }

        let defaultSocket = BinkpTCPSocket()
        XCTAssertThrowsError(try defaultSocket.connect(host: "[2001:db8::1]:24555", timeout: 5, allowIPv6: false)) { error in
            guard case BinkpTransportError.connectionFailed(let host, let port, let details) = error else {
                XCTFail("Expected connectionFailed for allowIPv6: false, got \(error)")
                return
            }
            XCTAssertEqual(host, "[2001:db8::1]")
            XCTAssertEqual(port, 24555)
            XCTAssertEqual(details, expectedDisabledReason)
        }

        #if canImport(Darwin)
        let sockType = SOCK_STREAM
        #else
        let sockType = Int32(SOCK_STREAM.rawValue)
        #endif

        // 3. IPv4 loopback connection succeeds with enableIPv6 = false and logs IPv4-only notice
        let storage = MailStorage(rootDirectory: tempRoot)
        let settings = InstanceSettings()
        settings.sysopName = "Rudi Timmermans"
        settings.stationName = "AfterShock Point"
        settings.location = "Belgium"
        settings.ftnAddresses = [try FTNAddress(address: "2:292/854.1@fidonet")]
        settings.uplinkFtnAddress = try FTNAddress(address: "2:292/854@fidonet")
        settings.useCramMD5 = false
        settings.connectionTimeout = 5

        let v4ServerFd = socket(AF_INET, sockType, 0)
        if v4ServerFd >= 0 {
            var v4Closed = false
            defer {
                if !v4Closed {
                    closeSocketFd(v4ServerFd)
                }
            }
            var reuseV4: Int32 = 1
            _ = setsockopt(v4ServerFd, SOL_SOCKET, SO_REUSEADDR, &reuseV4, socklen_t(MemoryLayout<Int32>.size))

            var v4BindAddr = sockaddr_in()
            #if canImport(Darwin)
            v4BindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            v4BindAddr.sin_family = sa_family_t(AF_INET)
            v4BindAddr.sin_port = 0
            XCTAssertEqual(inet_pton(AF_INET, "127.0.0.1", &v4BindAddr.sin_addr), 1)

            let v4BindRes = withUnsafePointer(to: &v4BindAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    bindSocketFd(v4ServerFd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if v4BindRes == 0 {
                XCTAssertEqual(listenSocketFd(v4ServerFd, 2), 0)
                var v4Assigned = sockaddr_in()
                var v4Len = socklen_t(MemoryLayout<sockaddr_in>.size)
                XCTAssertEqual(withUnsafeMutablePointer(to: &v4Assigned) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        getsockname(v4ServerFd, saPtr, &v4Len)
                    }
                }, 0)
                let v4Port = Int(UInt16(bigEndian: v4Assigned.sin_port))

                let v4Group = DispatchGroup()
                v4Group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { v4Group.leave() }
                    var clientAddr = sockaddr_in()
                    var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                            acceptSocketFd(v4ServerFd, saPtr, &clientLen)
                        }
                    }
                    guard clientFd >= 0 else { return }
                    defer { closeSocketFd(clientFd) }
                    guard sendFrameToFd(.command(.mNul, "SYS IPv4 Mock BBS"), fd: clientFd),
                          sendFrameToFd(.command(.mNul, "VER binkd/1.1a binkp/1.1"), fd: clientFd),
                          sendFrameToFd(.command(.mAdr, "2:292/854@fidonet"), fd: clientFd) else {
                        return
                    }
                    while let frame = readFrameFromFd(clientFd) {
                        if case .command(.mPwd, _) = frame {
                            _ = sendFrameToFd(.command(.mOk, "secure"), fd: clientFd)
                            _ = sendFrameToFd(.command(.mEob, ""), fd: clientFd)
                        } else if case .command(.mEob, _) = frame {
                            break
                        }
                    }
                }

                settings.enableIPv6 = false
                settings.uplinkInetAddress = "127.0.0.1"
                settings.uplinkInetPort = v4Port
                var v4Logs: [String] = []
                let v4Client = BinkpClient(settings: settings, storage: storage) { v4Logs.append($0) }
                let v4Result = try v4Client.poll()
                XCTAssertEqual(v4Result.remoteSystemName, "IPv4 Mock BBS")
                XCTAssertTrue(v4Logs.contains(NSLocalizedString("Binkp: IPv6 disabled (IPv4 only)", comment: "")))
                XCTAssertEqual(v4Group.wait(timeout: .now() + 5.0), .success)
                closeSocketFd(v4ServerFd)
                v4Closed = true
            }
        }

        // 4. Live IPv6 ::1 listener refuses poll when enableIPv6 = false and connects once enabled
        let v6ServerFd = socket(AF_INET6, sockType, 0)
        if v6ServerFd < 0 {
            throw XCTSkip("IPv6 sockets unavailable in this test environment (errno \(errno))")
        }
        var v6Closed = false
        defer {
            if !v6Closed {
                closeSocketFd(v6ServerFd)
            }
        }

        var reuseV6: Int32 = 1
        _ = setsockopt(v6ServerFd, SOL_SOCKET, SO_REUSEADDR, &reuseV6, socklen_t(MemoryLayout<Int32>.size))
        var v6BindAddr = sockaddr_in6()
        #if canImport(Darwin)
        v6BindAddr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        #endif
        v6BindAddr.sin6_family = sa_family_t(AF_INET6)
        v6BindAddr.sin6_port = 0
        XCTAssertEqual(inet_pton(AF_INET6, "::1", &v6BindAddr.sin6_addr), 1)

        let v6BindRes = withUnsafePointer(to: &v6BindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                bindSocketFd(v6ServerFd, saPtr, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
        if v6BindRes != 0 {
            throw XCTSkip("IPv6 loopback ::1 unavailable in this test environment (errno \(errno))")
        }
        XCTAssertEqual(listenSocketFd(v6ServerFd, 2), 0)

        var v6Assigned = sockaddr_in6()
        var v6Len = socklen_t(MemoryLayout<sockaddr_in6>.size)
        XCTAssertEqual(withUnsafeMutablePointer(to: &v6Assigned) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                getsockname(v6ServerFd, saPtr, &v6Len)
            }
        }, 0)
        let v6Port = Int(UInt16(bigEndian: v6Assigned.sin6_port))

        let v6Group = DispatchGroup()
        v6Group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { v6Group.leave() }
            var clientAddr = sockaddr_in6()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in6>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                    acceptSocketFd(v6ServerFd, saPtr, &clientLen)
                }
            }
            guard clientFd >= 0 else { return }
            defer { closeSocketFd(clientFd) }
            guard sendFrameToFd(.command(.mNul, "SYS IPv6 Toggle BBS"), fd: clientFd),
                  sendFrameToFd(.command(.mNul, "VER binkd/1.1a binkp/1.1"), fd: clientFd),
                  sendFrameToFd(.command(.mAdr, "2:292/854@fidonet"), fd: clientFd) else {
                return
            }
            while let frame = readFrameFromFd(clientFd) {
                if case .command(.mPwd, _) = frame {
                    _ = sendFrameToFd(.command(.mOk, "secure"), fd: clientFd)
                    _ = sendFrameToFd(.command(.mEob, ""), fd: clientFd)
                } else if case .command(.mEob, _) = frame {
                    break
                }
            }
        }

        settings.uplinkInetAddress = "[::1]"
        settings.uplinkInetPort = v6Port

        settings.enableIPv6 = false
        var disabledLogs: [String] = []
        let disabledClient = BinkpClient(settings: settings, storage: storage) { disabledLogs.append($0) }
        XCTAssertThrowsError(try disabledClient.poll()) { error in
            guard case BinkpTransportError.connectionFailed(_, _, let details) = error else {
                XCTFail("Expected connectionFailed when IPv6 disabled, got \(error)")
                return
            }
            XCTAssertEqual(details, expectedDisabledReason)
        }
        XCTAssertTrue(disabledLogs.contains(NSLocalizedString("Binkp: IPv6 disabled (IPv4 only)", comment: "")))

        settings.enableIPv6 = true
        let enabledClient = BinkpClient(settings: settings, storage: storage) { _ in }
        let v6Result = try enabledClient.poll()
        XCTAssertEqual(v6Result.remoteSystemName, "IPv6 Toggle BBS")
        XCTAssertEqual(v6Group.wait(timeout: .now() + 5.0), .success)
        closeSocketFd(v6ServerFd)
        v6Closed = true
    }

    func testBinkpGlobalIPv6LiteralParsingValidationAndPersistence() throws {
        let globalIPv6 = "2a02:a03f:83a9:c400:4df3:890a:8ec1:7cc0"

        // 1. Bare and bracketed parsing for global IPv6 literals
        let bare = try XCTUnwrap(BinkpTCPSocket.parseEndpoint(host: globalIPv6, defaultPort: 24554))
        XCTAssertEqual(bare.connectHost, globalIPv6)
        XCTAssertEqual(bare.displayHost, "[\(globalIPv6)]")
        XCTAssertEqual(bare.port, 24554)

        let bracketed = try XCTUnwrap(BinkpTCPSocket.parseEndpoint(host: "[\(globalIPv6)]:24555", defaultPort: 24554))
        XCTAssertEqual(bracketed.connectHost, globalIPv6)
        XCTAssertEqual(bracketed.displayHost, "[\(globalIPv6)]")
        XCTAssertEqual(bracketed.port, 24555)

        XCTAssertTrue(BinkpTCPSocket.isIPv6Literal(globalIPv6))
        XCTAssertTrue(BinkpTCPSocket.isIPv6Literal("[\(globalIPv6)]"))
        XCTAssertTrue(BinkpTCPSocket.isIPv6Literal(globalIPv6.uppercased()))
        XCTAssertTrue(BinkpTCPSocket.isIPv6Literal("::ffff:192.0.2.1"))
        XCTAssertTrue(BinkpTCPSocket.isIPv6Literal("fe80::1%en0"))

        // Reject malformed multi-colon strings and empty/whitespace zone IDs
        XCTAssertFalse(BinkpTCPSocket.isIPv6Literal("fe80::1%"))
        XCTAssertFalse(BinkpTCPSocket.isIPv6Literal("fe80::1%en 0"))
        XCTAssertFalse(BinkpTCPSocket.isIPv6Literal("foo:bar:baz"))
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "foo:bar:baz", defaultPort: 24554))
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "[foo:bar]", defaultPort: 24554))
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "\(globalIPv6):24554", defaultPort: 24554))
        XCTAssertNil(BinkpTCPSocket.parseEndpoint(host: "[fe80::1%]", defaultPort: 24554))

        // 2. Settings validation and UserDefaults round-trip preserve the IPv6 address
        let suiteName = "AftershockGlobalIPv6Test_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var raw = SettingsHelper.RawSettings.defaults()
        raw.sysopName = "Rudi Timmermans"
        raw.stationName = "AfterShock Point"
        raw.location = "Belgium"
        raw.ftnAddrs = "2:292/854.1"
        raw.uplinkFtnAddr = "2:292/854"
        raw.uplinkInetAddr = "  \(globalIPv6)  "
        raw.uplinkInetPort = "24554"

        let saved = try SettingsHelper.saveSettings(raw, to: defaults)
        XCTAssertEqual(saved.uplinkInetAddress, globalIPv6)
        XCTAssertEqual(saved.uplinkInetPort, 24554)
        XCTAssertTrue(saved.enableIPv6)

        let retrieved = try SettingsHelper.retrieveSettings(from: defaults)
        XCTAssertEqual(retrieved.uplinkInetAddress, globalIPv6)
        let resolvedDisplay = BinkpTCPSocket.resolveDisplayEndpoint(
            host: retrieved.uplinkInetAddress,
            port: retrieved.uplinkInetPort
        )
        XCTAssertEqual(resolvedDisplay.host, "[\(globalIPv6)]")
        XCTAssertEqual(resolvedDisplay.port, 24554)

        // 3. Disabling IPv6 rejects the global IPv6 address explicitly
        let disabledSocket = BinkpTCPSocket(ipv6Enabled: false)
        XCTAssertThrowsError(try disabledSocket.connect(host: globalIPv6, port: 24554, timeout: 5)) { error in
            guard case BinkpTransportError.connectionFailed(let host, let port, let details) = error else {
                XCTFail("Expected connectionFailed when IPv6 is disabled, got \(error)")
                return
            }
            XCTAssertEqual(host, "[\(globalIPv6)]")
            XCTAssertEqual(port, 24554)
            XCTAssertEqual(details, NSLocalizedString("IPv6 connections are disabled in Settings", comment: ""))
        }

        // 4. BinkpClient passes unbracketed global IPv6 target and allowIPv6 flag to transport
        final class RecordingBinkpTransport: BinkpTransport {
            var recordedHost: String?
            var recordedPort: Int?
            var recordedAllowIPv6: Bool?

            func connect(host: String, port: Int, timeout: TimeInterval) throws {
                try connect(host: host, port: port, timeout: timeout, allowIPv6: true)
            }

            func connect(host: String, port: Int, timeout: TimeInterval, allowIPv6: Bool) throws {
                recordedHost = host
                recordedPort = port
                recordedAllowIPv6 = allowIPv6
                throw BinkpTransportError.connectionFailed(host: "[\(host)]", port: port, details: "stubbed")
            }

            func writeFrame(_ frame: BinkpFrame, timeout: TimeInterval) throws {}
            func readFrame(timeout: TimeInterval) throws -> BinkpFrame { throw BinkpTransportError.connectionClosed }
            func hasReadableData(timeoutMs: Int32) throws -> Bool { return false }
            func close() {}
            func cancel() {}
        }

        let spy = RecordingBinkpTransport()
        let storage = MailStorage(rootDirectory: tempRoot)
        let settings = InstanceSettings(retrieved)
        var logs: [String] = []
        let client = BinkpClient(settings: settings, storage: storage, transport: spy) { logs.append($0) }
        XCTAssertThrowsError(try client.poll())
        XCTAssertEqual(spy.recordedHost, globalIPv6)
        XCTAssertEqual(spy.recordedPort, 24554)
        XCTAssertEqual(spy.recordedAllowIPv6, true)
        XCTAssertTrue(logs.contains { $0.contains("[\(globalIPv6)]:24554") })
    }

    // MARK: - Mail Cleanup (Manual & Monthly Retention) Tests

    func testMailStorageRetentionCleanupPreservesUnreadAndUnsentAcrossEchomailAndNetmail() throws {
        let storage = MailStorage(rootDirectory: tempRoot)
        storage.ensureAreaExists(tag: "FIDOTEST", description: "FidoNet Test Area")
        storage.ensureAreaExists(tag: "OLDONLY.ECHO", description: "Only Old Read")

        let now = Date(timeIntervalSince1970: 1_798_000_000)
        let oldDate = now.addingTimeInterval(-45 * 24 * 60 * 60)
        let recentDate = now.addingTimeInterval(-10 * 24 * 60 * 60)

        func makeMsg(
            id: String,
            area: String,
            subject: String,
            date: Date,
            isRead: Bool,
            isOutbound: Bool = false,
            isSent: Bool = false
        ) -> StoredMessage {
            return StoredMessage(
                id: id,
                areaTag: area,
                originalAreaTag: area == MailStorage.duplicateEchomailTag ? "FIDOTEST" : nil,
                fromName: "Alice",
                toName: "Bob",
                fromAddress: "2:292/100",
                toAddress: "2:292/854.1",
                subject: subject,
                date: date,
                dateString: FidoPacket.formatFTS1Date(date),
                body: "Body \(subject)",
                kludges: [],
                msgId: "2:292/100 \(id)",
                replyId: nil,
                isRead: isRead,
                isOutbound: isOutbound,
                isSent: isSent
            )
        }

        let seedMessages = [
            makeMsg(id: "e_old_read", area: "FIDOTEST", subject: "Echo Old Read", date: oldDate, isRead: true),
            makeMsg(id: "e_old_unread", area: "FIDOTEST", subject: "Echo Old Unread", date: oldDate, isRead: false),
            makeMsg(id: "e_old_unsent", area: "FIDOTEST", subject: "Echo Old Unsent", date: oldDate, isRead: true, isOutbound: true, isSent: false),
            makeMsg(id: "e_recent_read", area: "FIDOTEST", subject: "Echo Recent Read", date: recentDate, isRead: true),
            makeMsg(id: "o_old_read", area: "OLDONLY.ECHO", subject: "Only Old Read", date: oldDate, isRead: true),
            makeMsg(id: "d_old_read", area: MailStorage.duplicateEchomailTag, subject: "Dup Old Read", date: oldDate, isRead: true),
            makeMsg(id: "d_old_unread", area: MailStorage.duplicateEchomailTag, subject: "Dup Old Unread", date: oldDate, isRead: false),
            makeMsg(id: "n_old_read", area: MailStorage.netmailTag, subject: "Net Old Read", date: oldDate, isRead: true),
            makeMsg(id: "n_old_unread", area: MailStorage.netmailTag, subject: "Net Old Unread", date: oldDate, isRead: false),
            makeMsg(id: "n_recent_read", area: MailStorage.netmailTag, subject: "Net Recent Read", date: recentDate, isRead: true),
            makeMsg(id: "s_old_sent", area: MailStorage.sentNetmailTag, subject: "Sent Old Read", date: oldDate, isRead: true, isOutbound: true, isSent: true),
            makeMsg(id: "s_old_unsent", area: MailStorage.sentNetmailTag, subject: "Sent Old Unsent", date: oldDate, isRead: true, isOutbound: true, isSent: false),
            makeMsg(id: "s_recent_sent", area: MailStorage.sentNetmailTag, subject: "Sent Recent", date: recentDate, isRead: true, isOutbound: true, isSent: true)
        ]
        XCTAssertEqual(storage.addMessages(seedMessages), seedMessages.count)

        // Dry-run preview must report exact counts without deleting anything
        let echoPreview = storage.previewCleanup(scope: .echomail, olderThanDays: 30, referenceDate: now)
        XCTAssertEqual(echoPreview.echomailAreasRemoved, 2)
        XCTAssertEqual(echoPreview.duplicatesRemoved, 1)
        XCTAssertEqual(echoPreview.echomailRemoved, 3)
        XCTAssertEqual(echoPreview.netmailRemoved, 0)
        XCTAssertEqual(storage.getMessages(inArea: "FIDOTEST").count, 4)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.duplicateEchomailTag).count, 2)

        // Execute Echomail cleanup: Netmail & Sent Netmail remain untouched, echo subscriptions stay intact
        let echoResult = storage.cleanupMessages(scope: .echomail, olderThanDays: 30, referenceDate: now)
        XCTAssertEqual(echoResult, echoPreview)

        let remainingFido = storage.getMessages(inArea: "FIDOTEST")
        XCTAssertEqual(Set(remainingFido.map { $0.id }), Set(["e_old_unread", "e_old_unsent", "e_recent_read"]))
        XCTAssertEqual(storage.getMessages(inArea: "OLDONLY.ECHO").count, 0)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.duplicateEchomailTag).map { $0.id }, ["d_old_unread"])
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.netmailTag).count, 3)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.sentNetmailTag).count, 3)

        let areasAfterEcho = storage.getAreas()
        let oldOnlyMeta = try XCTUnwrap(areasAfterEcho.first(where: { $0.tag == "OLDONLY.ECHO" }))
        XCTAssertEqual(oldOnlyMeta.areaDescription, "Only Old Read")
        XCTAssertEqual(oldOnlyMeta.totalCount, 0)
        XCTAssertEqual(oldOnlyMeta.unreadCount, 0)

        // Execute Netmail cleanup: cleans read Netmail & Sent Netmail > 30 days, keeping unread & unsent
        let netPreview = storage.previewCleanup(scope: .netmail, olderThanDays: 30, referenceDate: now)
        XCTAssertEqual(netPreview.inboxNetmailRemoved, 1)
        XCTAssertEqual(netPreview.sentNetmailRemoved, 1)
        XCTAssertEqual(netPreview.netmailRemoved, 2)

        let netResult = storage.cleanupMessages(scope: .netmail, olderThanDays: 30, referenceDate: now)
        XCTAssertEqual(netResult, netPreview)
        XCTAssertEqual(Set(storage.getMessages(inArea: MailStorage.netmailTag).map { $0.id }), Set(["n_old_unread", "n_recent_read"]))
        XCTAssertEqual(Set(storage.getMessages(inArea: MailStorage.sentNetmailTag).map { $0.id }), Set(["s_old_unsent", "s_recent_sent"]))

        // Verify persistence across disk reload
        let reopened = MailStorage(rootDirectory: tempRoot)
        XCTAssertEqual(Set(reopened.getMessages(inArea: "FIDOTEST").map { $0.id }), Set(["e_old_unread", "e_old_unsent", "e_recent_read"]))
        XCTAssertTrue(reopened.getMessages(inArea: "OLDONLY.ECHO").isEmpty)
        XCTAssertEqual(reopened.getAreas().first(where: { $0.tag == "OLDONLY.ECHO" })?.areaDescription, "Only Old Read")
        XCTAssertEqual(reopened.getMessages(inArea: MailStorage.duplicateEchomailTag).map { $0.id }, ["d_old_unread"])
        XCTAssertEqual(Set(reopened.getMessages(inArea: MailStorage.netmailTag).map { $0.id }), Set(["n_old_unread", "n_recent_read"]))
        XCTAssertEqual(Set(reopened.getMessages(inArea: MailStorage.sentNetmailTag).map { $0.id }), Set(["s_old_unsent", "s_recent_sent"]))
    }

    func testMailCleanupManagerMonthlyScheduleAndManualCleanup() throws {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

        let jan31 = utcCal.date(from: DateComponents(year: 2027, month: 1, day: 31, hour: 12, minute: 0, second: 0))!
        let feb15 = utcCal.date(from: DateComponents(year: 2027, month: 2, day: 15, hour: 12, minute: 0, second: 0))!
        let feb28 = utcCal.date(from: DateComponents(year: 2027, month: 2, day: 28, hour: 12, minute: 0, second: 0))!
        let mar05 = utcCal.date(from: DateComponents(year: 2027, month: 3, day: 5, hour: 12, minute: 0, second: 0))!
        let apr10 = utcCal.date(from: DateComponents(year: 2027, month: 4, day: 10, hour: 12, minute: 0, second: 0))!

        XCTAssertTrue(MailCleanupManager.isMonthlyCleanupDue(lastRun: nil, now: jan31, calendar: utcCal))
        XCTAssertFalse(MailCleanupManager.isMonthlyCleanupDue(lastRun: jan31, now: feb15, calendar: utcCal))
        XCTAssertTrue(MailCleanupManager.isMonthlyCleanupDue(lastRun: jan31, now: feb28, calendar: utcCal))

        let suiteName = "AftershockMailCleanupTest_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = MailStorage(rootDirectory: tempRoot)
        let oldEchoDate = jan31.addingTimeInterval(-45 * 24 * 60 * 60)
        let oldNetDate = jan31.addingTimeInterval(-45 * 24 * 60 * 60)
        let febOldEchoDate = jan31.addingTimeInterval(2 * 24 * 60 * 60) // >30 days old by mar05

        _ = storage.addMessages([
            StoredMessage(
                id: "mc_echo_1",
                areaTag: "FIDOTEST",
                fromName: "Alice",
                toName: "All",
                fromAddress: "2:292/100",
                toAddress: "2:292/854",
                subject: "Old Echo 1",
                date: oldEchoDate,
                dateString: FidoPacket.formatFTS1Date(oldEchoDate),
                body: "Old 1",
                kludges: [],
                msgId: "2:292/100 mc0001",
                replyId: nil,
                isRead: true
            ),
            StoredMessage(
                id: "mc_echo_2",
                areaTag: "FIDOTEST",
                fromName: "Alice",
                toName: "All",
                fromAddress: "2:292/100",
                toAddress: "2:292/854",
                subject: "Old Echo 2",
                date: febOldEchoDate,
                dateString: FidoPacket.formatFTS1Date(febOldEchoDate),
                body: "Old 2",
                kludges: [],
                msgId: "2:292/100 mc0002",
                replyId: nil,
                isRead: true
            ),
            StoredMessage(
                id: "mc_net_1",
                areaTag: MailStorage.netmailTag,
                fromName: "Bob",
                toName: "Rudi",
                fromAddress: "2:292/101",
                toAddress: "2:292/854.1",
                subject: "Old Netmail",
                date: oldNetDate,
                dateString: FidoPacket.formatFTS1Date(oldNetDate),
                body: "Net 1",
                kludges: [],
                msgId: "2:292/101 mc0003",
                replyId: nil,
                isRead: true
            )
        ])

        var loggedMessages: [String] = []
        let manager = MailCleanupManager(
            storage: storage,
            defaults: defaults,
            calendar: utcCal,
            logger: { loggedMessages.append($0) }
        )

        // 1. Both monthly toggles OFF -> scheduled check does nothing
        XCTAssertFalse(manager.isMonthlyEchomailEnabled)
        XCTAssertFalse(manager.isMonthlyNetmailEnabled)
        let expDisabled = expectation(description: "Disabled scheduled cleanup")
        manager.runScheduledCleanupIfDue(now: jan31) { result in
            XCTAssertNil(result)
            expDisabled.fulfill()
        }
        wait(for: [expDisabled], timeout: 2.0)
        XCTAssertEqual(storage.getMessages(inArea: "FIDOTEST").count, 2)
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.netmailTag).count, 1)

        // 2. Enable only Monthly Echomail Cleanup -> cleans Echomail on first due run, leaves Netmail alone
        SettingsHelper.persistMailCleanupPreferences(monthlyCleanEchomail: true, monthlyCleanNetmail: false, to: defaults)
        XCTAssertTrue(manager.isMonthlyEchomailEnabled)
        XCTAssertFalse(manager.isMonthlyNetmailEnabled)

        let expFirstMonthly = expectation(description: "First monthly echomail cleanup")
        manager.runScheduledCleanupIfDue(now: jan31) { result in
            XCTAssertEqual(result?.echomailRemoved, 1)
            XCTAssertEqual(result?.netmailRemoved, 0)
            expFirstMonthly.fulfill()
        }
        wait(for: [expFirstMonthly], timeout: 2.0)
        XCTAssertEqual(storage.getMessages(inArea: "FIDOTEST").map { $0.id }, ["mc_echo_2"])
        XCTAssertEqual(storage.getMessages(inArea: MailStorage.netmailTag).count, 1)
        XCTAssertEqual(manager.lastCleanupDate(for: .echomail), jan31)
        XCTAssertNil(manager.lastCleanupDate(for: .netmail))
        XCTAssertTrue(loggedMessages.contains(String(
            format: NSLocalizedString("Monthly cleanup: removed %d old Echomail message(s)", comment: ""),
            1
        )))

        // 3. Re-checking before 1 month passes skips cleanup
        let expNotDueYet = expectation(description: "Monthly cleanup not due on Feb 15")
        manager.runScheduledCleanupIfDue(now: feb15) { result in
            XCTAssertNil(result)
            expNotDueYet.fulfill()
        }
        wait(for: [expNotDueYet], timeout: 2.0)

        // 4. Re-checking after 1 month passes (Mar 5) runs Echomail cleanup again
        let expNextMonth = expectation(description: "Monthly cleanup due on Mar 5")
        manager.runScheduledCleanupIfDue(now: mar05) { result in
            XCTAssertEqual(result?.echomailRemoved, 1)
            expNextMonth.fulfill()
        }
        wait(for: [expNextMonth], timeout: 2.0)
        XCTAssertTrue(storage.getMessages(inArea: "FIDOTEST").isEmpty)
        XCTAssertEqual(manager.lastCleanupDate(for: .echomail), mar05)

        // 5. Manual cleanup for Netmail works even when monthly Netmail auto-cleanup is OFF
        let manualNetResult = manager.cleanNowSync(scope: .netmail, referenceDate: apr10)
        XCTAssertEqual(manualNetResult.netmailRemoved, 1)
        XCTAssertTrue(storage.getMessages(inArea: MailStorage.netmailTag).isEmpty)
        XCTAssertEqual(manager.lastCleanupDate(for: .netmail), apr10)
        XCTAssertTrue(loggedMessages.contains(String(
            format: NSLocalizedString("Manual cleanup: removed %d old Netmail message(s)", comment: ""),
            1
        )))
    }

    func testMailCleanupSettingsPersistenceAndLocalizationAcrossSupportedLanguages() throws {
        let suiteName = "AftershockMailCleanupSettingsTest_\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Defaults must be false (opt-in)
        let initialRaw = SettingsHelper.loadRawSettings(from: defaults)
        XCTAssertFalse(initialRaw.monthlyCleanEchomail)
        XCTAssertFalse(initialRaw.monthlyCleanNetmail)

        // Immediate persistence updates UserDefaults cleanly
        SettingsHelper.persistMailCleanupPreferences(
            monthlyCleanEchomail: true,
            monthlyCleanNetmail: false,
            to: defaults
        )
        var loaded = SettingsHelper.loadRawSettings(from: defaults)
        XCTAssertTrue(loaded.monthlyCleanEchomail)
        XCTAssertFalse(loaded.monthlyCleanNetmail)

        // Full saveSettings & retrieveSettings round-trip
        var raw = SettingsHelper.RawSettings.defaults()
        raw.sysopName = "Rudi Timmermans"
        raw.stationName = "AfterShock Point"
        raw.location = "Belgium"
        raw.ftnAddrs = "2:292/854.1"
        raw.uplinkFtnAddr = "2:292/854"
        raw.uplinkInetAddr = "binkd.example.org"
        raw.monthlyCleanEchomail = true
        raw.monthlyCleanNetmail = true

        let saved = try SettingsHelper.saveSettings(raw, to: defaults)
        XCTAssertTrue(saved.monthlyCleanEchomail)
        XCTAssertTrue(saved.monthlyCleanNetmail)
        XCTAssertTrue(InstanceSettings(saved).monthlyCleanEchomail)
        XCTAssertTrue(InstanceSettings(saved).monthlyCleanNetmail)

        let retrieved = try SettingsHelper.retrieveSettings(from: defaults)
        XCTAssertTrue(retrieved.monthlyCleanEchomail)
        XCTAssertTrue(retrieved.monthlyCleanNetmail)

        defaults.set("no", forKey: SettingsHelper.Keys.monthlyCleanEchomail)
        defaults.set("yes", forKey: SettingsHelper.Keys.monthlyCleanNetmail)
        loaded = SettingsHelper.loadRawSettings(from: defaults)
        XCTAssertFalse(loaded.monthlyCleanEchomail)
        XCTAssertTrue(loaded.monthlyCleanNetmail)

        // Verify all new Mail Cleanup UI strings exist and are translated in en, nl, ru
        let appBundle = Bundle(for: BinkpClient.self)
        let cleanupNoArgKeys = [
            "Mail Cleanup",
            "Automatically or manually remove read messages older than 30 days. Echomail cleanup covers echo areas and Duplicates; Netmail cleanup covers Netmail and Sent Netmail. Unread and unsent messages are always kept.",
            "Monthly Echomail Cleanup",
            "Monthly Netmail Cleanup",
            "Clean Up Echomail Now",
            "Clean Up Netmail Now",
            "Cleaning…",
            "Up to date",
            "Echomail Cleanup",
            "Netmail Cleanup",
            "No read Echomail messages older than 30 days were found. Unread and unsent messages are always kept.",
            "No read Netmail messages older than 30 days were found. Unread and unsent messages are always kept.",
            "Clean Up Echomail",
            "Clean Up Netmail",
            "Clean Up",
            "Cleanup Complete"
        ]
        let cleanupFormatChecks: [(key: String, args: [CVarArg])] = [
            ("%d eligible", [4]),
            ("Last cleanup: %@", ["02 Jan 27  08:00"]),
            ("Delete %d read Echomail message(s) older than 30 days (%d in echo areas, %d in Duplicates)? Unread and unsent messages will be kept. This cannot be undone.", [10, 7, 3]),
            ("Delete %d read Echomail message(s) older than 30 days? Unread and unsent messages will be kept. This cannot be undone.", [10]),
            ("Delete %d read Netmail message(s) older than 30 days (%d in Netmail, %d in Sent Netmail)? Unread and unsent messages will be kept. This cannot be undone.", [8, 5, 3]),
            ("Delete %d read Netmail message(s) older than 30 days? Unread and unsent messages will be kept. This cannot be undone.", [8]),
            ("Removed %d read Echomail message(s) older than 30 days.", [10]),
            ("Removed %d read Netmail message(s) older than 30 days.", [8])
        ]

        var tables: [String: [String: String]] = [:]
        for lang in ["en", "nl", "ru"] {
            let lprojPath = try XCTUnwrap(appBundle.path(forResource: lang, ofType: "lproj"), "Missing \(lang).lproj")
            let stringsPath = (lprojPath as NSString).appendingPathComponent("Localizable.strings")
            let dict = try XCTUnwrap(NSDictionary(contentsOfFile: stringsPath) as? [String: String])
            tables[lang] = dict

            for key in cleanupNoArgKeys {
                let value = dict[key]
                XCTAssertNotNil(value, "Missing key '\(key)' in \(lang).lproj")
                XCTAssertFalse((value ?? "").isEmpty, "Empty value for '\(key)' in \(lang).lproj")
            }
            for item in cleanupFormatChecks {
                let template = try XCTUnwrap(dict[item.key], "Missing format key '\(item.key)' in \(lang).lproj")
                let formatted = String(format: template, arguments: item.args)
                XCTAssertFalse(formatted.isEmpty)
            }
        }

        let enTable = try XCTUnwrap(tables["en"])
        let nlTable = try XCTUnwrap(tables["nl"])
        let ruTable = try XCTUnwrap(tables["ru"])
        for key in cleanupNoArgKeys {
            XCTAssertNotEqual(nlTable[key], enTable[key], "Dutch translation missing for '\(key)'")
            XCTAssertNotEqual(ruTable[key], enTable[key], "Russian translation missing for '\(key)'")
        }
    }
}

private func closeSocketFd(_ fd: Int32) {
    #if canImport(Darwin)
    _ = Darwin.close(fd)
    #else
    _ = Glibc.close(fd)
    #endif
}

private func bindSocketFd(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    #if canImport(Darwin)
    return Darwin.bind(fd, addr, len)
    #else
    return Glibc.bind(fd, addr, len)
    #endif
}

private func listenSocketFd(_ fd: Int32, _ backlog: Int32) -> Int32 {
    #if canImport(Darwin)
    return Darwin.listen(fd, backlog)
    #else
    return Glibc.listen(fd, backlog)
    #endif
}

private func acceptSocketFd(_ fd: Int32, _ addr: UnsafeMutablePointer<sockaddr>, _ len: UnsafeMutablePointer<socklen_t>) -> Int32 {
    #if canImport(Darwin)
    return Darwin.accept(fd, addr, len)
    #else
    return Glibc.accept(fd, addr, len)
    #endif
}

private func sendFrameToFd(_ frame: BinkpFrame, fd: Int32) -> Bool {
    let data = frame.encode()
    var sentTotal = 0
    return data.withUnsafeBytes { rawPtr in
        guard let base = rawPtr.baseAddress else { return false }
        while sentTotal < data.count {
            #if canImport(Darwin)
            let n = Darwin.send(fd, base.advanced(by: sentTotal), data.count - sentTotal, 0)
            #else
            let n = Glibc.send(fd, base.advanced(by: sentTotal), data.count - sentTotal, Int32(MSG_NOSIGNAL))
            #endif
            if n > 0 {
                sentTotal += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }
}

private func readExactFromFd(_ fd: Int32, count: Int) -> Data? {
    if count == 0 { return Data() }
    var buffer = [UInt8](repeating: 0, count: count)
    var readTotal = 0
    while readTotal < count {
        let n: Int = buffer.withUnsafeMutableBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return -1 }
            #if canImport(Darwin)
            return Darwin.recv(fd, base.advanced(by: readTotal), count - readTotal, 0)
            #else
            return Glibc.recv(fd, base.advanced(by: readTotal), count - readTotal, 0)
            #endif
        }
        if n > 0 {
            readTotal += n
        } else if n < 0 && errno == EINTR {
            continue
        } else {
            return nil
        }
    }
    return Data(buffer)
}

private func readFrameFromFd(_ fd: Int32) -> BinkpFrame? {
    guard let headerBytes = readExactFromFd(fd, count: 2),
          let header = BinkpFrame.decodeHeader(headerBytes) else {
        return nil
    }
    let payload: Data
    if header.length > 0 {
        guard let body = readExactFromFd(fd, count: header.length) else { return nil }
        payload = body
    } else {
        payload = Data()
    }
    return BinkpFrame.decode(isCommand: header.isCommand, payload: payload)
}

