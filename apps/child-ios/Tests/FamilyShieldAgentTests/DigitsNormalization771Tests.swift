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

    func testPairingCodeAcceptsTypedPartialDigitsAndDeletion() {
        XCTAssertEqual(PairingCodeInput.apply(""), .accept(""))
        XCTAssertEqual(PairingCodeInput.apply("2"), .accept("2"))
        XCTAssertEqual(PairingCodeInput.apply("24682"), .accept("24682"))
        XCTAssertEqual(PairingCodeInput.apply("246824"), .accept("246824"))
        // Deletion from a complete code stays accepted at every shorter length.
        XCTAssertEqual(PairingCodeInput.apply("24682"), .accept("24682"))
        XCTAssertEqual(PairingCodeInput.apply(""), .accept(""))
    }

    func testPairingCodeAcceptsLeadingZeroAndMixedSupportedForms() {
        XCTAssertEqual(PairingCodeInput.apply("٠٢٤٦٨٠"), .accept("024680"))
        XCTAssertEqual(PairingCodeInput.apply("۲۴۶۸۲۴"), .accept("246824"))
        XCTAssertEqual(PairingCodeInput.apply("٢٤6٨٢٤"), .accept("246824"))
        XCTAssertEqual(PairingCodeInput.apply("٠"), .accept("0"))
    }

    func testPairingCodeRejectsInvalidMixedPasteAsAWhole() {
        // The field starts with a valid partial code; a refused paste must leave it untouched,
        // never drop the bad characters and keep the rest as a different value.
        var field = "24682"
        for paste in ["٢٤x٦٨", "٢٤½٦٨٢٤", "٢٤②٦٨٢٤", "½②", "246824x", "٢٤ ٦٨"] {
            XCTAssertEqual(PairingCodeInput.apply(paste), .reject, "synthetic paste: \(paste)")
            if case .accept(let value) = PairingCodeInput.apply(paste) {
                field = value
            }
            XCTAssertEqual(field, "24682", "field must keep its previous value after: \(paste)")
        }
    }

    func testPairingCodeRejectsOverlengthPasteAsAWhole() {
        var field = "2468"
        for paste in ["1234567", "١٢٣٤٥٦٧", "۲۴۶۸۲۴۶", "٢٤٦٨٢٤٦"] {
            XCTAssertEqual(PairingCodeInput.apply(paste), .reject, "synthetic paste: \(paste)")
            if case .accept(let value) = PairingCodeInput.apply(paste) {
                field = value
            }
            XCTAssertEqual(field, "2468", "field must not truncate an overlong paste: \(paste)")
        }
    }

    func testPairingSubmitRequiresSixNormalizedAsciiDigits() {
        for valid in ["246824", "٢٤٦٨٢٤", "۲۴۶۸۲۴", "٢٤6٨٢٤", "024680"] {
            XCTAssertTrue(PairingCodeInput.isValidForSubmit(valid), "synthetic code: \(valid)")
        }
        for invalid in ["", "24682", "2468246", "٢٤½٦٨٢٤", "٢٤x٦٨٢٤", "½②"] {
            XCTAssertFalse(PairingCodeInput.isValidForSubmit(invalid), "synthetic code: \(invalid)")
        }
    }

    func testKeycapDigitEmojiIsRefusedAsNotAnAsciiDigit() {
        // A keycap emoji such as 1️⃣ is one Character and can order inside "0"..."9"; it is not
        // one of the three supported digit forms and must be refused as a whole.
        for keycap in ["1️⃣", "0️⃣", "9️⃣"] {
            XCTAssertNil(PairingCodeInput.validated(keycap), "keycap must not validate: \(keycap)")
            XCTAssertEqual(PairingCodeInput.apply(keycap), .reject, "keycap must reject: \(keycap)")
            XCTAssertEqual(PairingCodeInput.apply("٢٤" + keycap), .reject, "mixed keycap must reject: \(keycap)")
        }
        XCTAssertFalse(PairingCodeInput.isValidForSubmit("٢٤٦٨٢" + "1️⃣"))
    }

    func testKeycapPinIsRefusedAsNotDigitsInThePinRule() {
        let notDigits = ParentPin.validationError("1234x")
        let keycapPins = ["1️⃣2️⃣3️⃣4️⃣", "12" + "3️⃣" + "4", "٢٤" + "6️⃣" + "8", "0️⃣0️⃣0️⃣0️⃣"]
        for pin in keycapPins {
            XCTAssertEqual(ParentPin.validationError(pin), notDigits, "keycap PIN must get pin_not_digits: \(pin)")
            XCTAssertNotNil(ParentPin.validationError(pin))
        }
        // Existing stored ASCII hashes stay valid.
        let stored = try? XCTUnwrap(ParentPin.hash("2468"))
        XCTAssertTrue(ParentPin.verify("٢٤٦٨", stored: stored!))
        XCTAssertFalse(ParentPin.verify("٢٤" + "6️⃣" + "8", stored: stored!))
    }
}
