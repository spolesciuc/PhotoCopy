import XCTest
import PhotoCore

final class LocalizationTests: XCTestCase {
    func testSupportedLanguagesHaveCompleteCatalogs() {
        let keys = ["connect", "chooseMonths", "largeFiles", "deletePhoneWarning", "journalOpenError"]
        let expected = ["Connect your iPhone", "Подключите iPhone", "Conecta el iPhone", "iPhone’u bağlayın"]

        XCTAssertEqual(AppLanguage.allCases.map { $0.text("connect") }, expected)
        for language in AppLanguage.allCases {
            for key in keys {
                XCTAssertNotEqual(language.text(key), key)
            }
            XCTAssertNotEqual(language.month(12), "")
            XCTAssertEqual(language.month(0), language.text("undated"))
        }
    }
}
