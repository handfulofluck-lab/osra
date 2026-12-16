import XCTest
@testable import FamilyShieldAgent

/// Synthetic fail-first coverage for #771 iPhone Swift decimal forms.
/// No real PINs or pairing codes are used.
final class DigitsNormalization771Tests: XCTestCase {

    private var secrets: InMemorySecretStore!

    override func setUp() {
        super.setUp()
        secrets = InMemorySecretStore()
        AgentIdentityStore.secrets = secrets
        ParentPinStore.clear()
    }

    override func tearDown() {
        ParentPinStore.clear()
        super.tearDown()
    }

    func testPinValidationAcceptsSupportedDecimalForms() {
        for pin in ["2468", "٢٤٦٨", "۲۴۶۸", "٢٤6٨"] {
            XCTAssertNil(ParentPin.validationError(pin), "synthetic form: \(pin)")
        }
    }

    func testPinValidationRejectsUnsupportedNumericSymbols() {
        for pin in ["½⅔½②", "٢٤½٨", "②②②②"] {
            XCTAssertNotNil(ParentPin.validationError(pin), "must not normalize: \(pin)")
        }
    }

    func testExistingAsciiPinVerifiesWithEverySupportedForm() throws {
        let stored = try XCTUnwrap(ParentPin.hash("2468"))
        for attempt in ["2468", "٢٤٦٨", "۲۴۶۸", "٢٤6٨"] {
            XCTAssertTrue(ParentPin.verify(attempt, stored: stored), "synthetic form: \(attempt)")
        }
    }

    func testPinSetFromEachFormIsStoredCanonicalAndMatchesOtherForms() {
        for pin in ["٢٤٦٨", "۲۴۶۸", "٢٤6٨"] {
            ParentPinStore.clear()
            XCTAssertTrue(ParentPinStore.set(pin), "set synthetic form: \(pin)")
            for attempt in ["2468", "٢٤٦٨", "۲۴۶۸", "٢٤6٨"] {
                XCTAssertEqual(ParentPinStore.check(attempt), .ok, "\(pin) -> \(attempt)")
            }
        }
    }

    func testLeadingZeroAndWeakValidationArePreserved() throws {
        XCTAssertNil(ParentPin.validationError("٠٢٤٦"))
        XCTAssertTrue(ParentPin.verify("٠٢٤٦", stored: try XCTUnwrap(ParentPin.hash("0246"))))
        XCTAssertNotNil(ParentPin.validationError("١١١١"))
        XCTAssertNotNil(ParentPin.validationError("١٢٣٤"))
        XCTAssertEqual(ParentPin.validationError("١٢٣٤"), ParentPin.validationError("1234"))
    }

    func testPairingClaimNormalizesSupportedDecimalForms() {
        let cases: [(String, String)] = [
            ("٢٤٦٨٢٤", "246824"),
            ("۲۴۶۸۲۴", "246824"),
            ("٢٤6٨٢٤", "246824"),
            ("٠٢٤٦٨٠", "024680"),
        ]
        for (raw, expected) in cases {
            let payload = PairingClient.claimPayload(code: raw, deviceName: nil, device: .thisPhone())
            XCTAssertEqual(payload["code"] as? String, expected, "synthetic code form: \(raw)")
        }
    }

    func testNormalizerLeavesUnsupportedNumericSymbolsUnchanged() {
        XCTAssertEqual(SupportedDigits.normalize("½②"), "½②")
        XCTAssertEqual(SupportedDigits.normalize("٠٢٤٦½"), "0246½")
        XCTAssertEqual(SupportedDigits.normalize("۰۲۴۶②"), "0246②")
    }

    func testPairingViewUsesRestrictedNormalizerNotNumericFilter() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/FamilyShieldAgent/PairingView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertFalse(text.contains("filter(\\.isNumber)"), "PairingView must not accept every numeric symbol")
        XCTAssertTrue(text.contains("SupportedDigits.normalize"), "PairingView normalizes the supported decimal forms")
    }
}
