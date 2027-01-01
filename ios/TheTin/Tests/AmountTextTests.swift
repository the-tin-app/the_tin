import XCTest
@testable import TheTin

/// What a price field shows has to be what it reads back, in every language the phone can be in.
final class AmountTextTests: XCTestCase {
    private let locales = ["en_US", "en_GB", "de_DE", "fr_FR", "it_IT", "es_ES", "pt_BR", "de_CH", "ja_JP"]
        .map(Locale.init(identifier:))

    /// The bug: a field filled with "12.99" read back as 1,299 on a phone where a dot groups
    /// thousands, so opening a card and tapping Save multiplied its price by a hundred.
    func testASavedAmountReadsBackAsItselfInEveryLanguage() throws {
        for locale in locales {
            for amount in [0.0, 0.05, 1.5, 12.99, 40, 999.9, 1234.56, 1_000_000] {
                let shown = AmountText.field(amount, locale: locale)
                XCTAssertEqual(try XCTUnwrap(AmountText.parse(shown, locale: locale)), amount, accuracy: 0.0001,
                               "\(amount) shown as \(shown) in \(locale.identifier)")
            }
        }
    }

    func testTheFieldUsesThePhonesOwnDecimalMark() {
        XCTAssertEqual(AmountText.field(12.99, locale: Locale(identifier: "de_DE")), "12,99")
        XCTAssertEqual(AmountText.field(12.99, locale: Locale(identifier: "en_US")), "12.99")
        XCTAssertEqual(AmountText.field(12.5, locale: Locale(identifier: "en_US")), "12.50")
        XCTAssertEqual(AmountText.field(40, locale: Locale(identifier: "de_DE")), "40")
        XCTAssertEqual(AmountText.field(nil), "")
    }

    func testTheOtherMarkMeansDecimalsUnlessItCouldBeThousands() {
        let de = Locale(identifier: "de_DE"), us = Locale(identifier: "en_US")
        XCTAssertEqual(AmountText.parse("12.99", locale: de), 12.99)
        XCTAssertEqual(AmountText.parse("1.234", locale: de), 1234)
        XCTAssertEqual(AmountText.parse("1.234,56", locale: de), 1234.56)
        XCTAssertEqual(AmountText.parse("12,99", locale: us), 12.99)
        XCTAssertEqual(AmountText.parse("1,234", locale: us), 1234)
        XCTAssertEqual(AmountText.parse("1,234.56", locale: us), 1234.56)
    }

    /// A card's share of a box can be finer than a cent. Showing it rounded and saving the rounded
    /// text would change a price nobody touched.
    func testUntouchedTextKeepsTheSavedNumber() {
        let share = 4.166666
        for locale in locales {
            XCTAssertEqual(AmountText.parse(AmountText.field(share, locale: locale), saved: share, locale: locale), share)
        }
        XCTAssertEqual(AmountText.parse("5", saved: share, locale: locales[0]), 5)
        XCTAssertNil(AmountText.parse("", saved: share, locale: locales[0]))
    }
}
