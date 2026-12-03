import XCTest

// Drives only the actual OpenMuse QA app and its visible system keyboard.
final class PdfNativeImeUITests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "com.openmuseai.mobile.acceptance")
  override func setUpWithError() throws {
    continueAfterFailure = false
    app.activate()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    XCTAssertEqual(app.secureTextFields.count, 0)
  }
  private func snapshot(_ name: String) {
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = name
    image.lifetime = .keepAlways
    add(image)
    let tree = XCTAttachment(string: app.debugDescription)
    tree.name = name + "-accessibility"
    tree.lifetime = .keepAlways
    add(tree)
    print("PDF_IME_UI_BEGIN\n\(app.debugDescription)\nPDF_IME_UI_END")
  }
  func test00InspectKeyboard() {
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 30))
    snapshot("native-ime-keyboard-before")
  }
  func test10TypePinyin() {
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 20))
    for character in "zhongwen" {
      let key = keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", String(character))).firstMatch
      XCTAssertTrue(key.waitForExistence(timeout: 5), "Expected actual visible Pinyin letter key")
      key.tap()
    }
    snapshot("native-ime-live-pinyin")
  }
  func test20CommitChineseCandidate() {
    let candidate = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "中文")).firstMatch
    XCTAssertTrue(candidate.waitForExistence(timeout: 20), "The actual Pinyin candidate must exist")
    XCTAssertTrue(candidate.isHittable)
    candidate.tap()
    snapshot("native-ime-chinese-candidate-committed")
  }
}
