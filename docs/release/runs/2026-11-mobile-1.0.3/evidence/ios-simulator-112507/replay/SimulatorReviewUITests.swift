import XCTest

final class SimulatorReviewUITests: XCTestCase {
  let app = XCUIApplication(bundleIdentifier: "com.openmuseai.mobile")
  override func setUpWithError() throws {
    continueAfterFailure = false
    app.activate()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
  }
  func capture(_ name: String) {
    XCTAssertEqual(app.secureTextFields.count, 0)
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    print("SIMULATOR_REVIEW_UI_BEGIN\n\(app.debugDescription)\nSIMULATOR_REVIEW_UI_END")
  }
  func test01SelectUSAndInspectConsent() throws {
    XCTAssertTrue(app.buttons["United States"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Continue"].isEnabled)
    app.buttons["United States"].tap()
    XCTAssertTrue(app.buttons["Continue"].isEnabled)
    app.buttons["Continue"].tap()
    XCTAssertTrue(app.links.matching(NSPredicate(format: "label BEGINSWITH %@", "Privacy Policy")).firstMatch.waitForExistence(timeout: 15))
    capture("review112507-us-legal-consent")
  }
  func test02ConsentRefusalRestartAndContinue() throws {
    let accept = app.buttons["Agree and continue"]
    XCTAssertTrue(accept.waitForExistence(timeout: 10))
    let checkbox = app.switches.firstMatch
    XCTAssertEqual(checkbox.value as? String, "0")
    XCTAssertFalse(accept.isEnabled)
    capture("review112507-consent-unchecked")
    app.buttons["Not now"].tap()
    XCTAssertFalse(accept.isEnabled)
    XCTAssertEqual(checkbox.value as? String, "0")
    app.terminate()
    app.activate()
    XCTAssertTrue(accept.waitForExistence(timeout: 20))
    XCTAssertEqual(checkbox.value as? String, "0")
    capture("review112507-refusal-survives-restart")
    checkbox.tap()
    XCTAssertEqual(checkbox.value as? String, "1")
    XCTAssertTrue(accept.isEnabled)
    accept.tap()
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout: 30))
    capture("review112507-us-home")
  }
  func test12LocalizedDocumentTitleAndEditing() throws {
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:30))
    app.staticTexts["Home"].firstMatch.tap()
    let guide = app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@", "OpenMuse Smart Document Guide.musedoc\nDocuments")).firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout:20))
    guide.tap()
    XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout:25))
    XCTAssertFalse(app.buttons["编辑"].exists)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "Saved on this device")).firstMatch.exists)
    capture("review112507-smart-document-english-title")
    app.buttons["Edit"].tap()
    XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout:10))
    capture("review112507-smart-document-editor")
  }

  func test13SmartDocumentEditUndoRedoAndReopen() throws {
    if app.buttons["Done"].exists { app.buttons["Done"].tap() }
    app.buttons["Edit"].tap()
    let marker = "Qaiosreviewed"
    app.buttons["Return"].firstMatch.tap()
    for letter in marker {
      app.keys.matching(NSPredicate(format:"label ==[c] %@",String(letter))).firstMatch.tap()
    }
    app.keys["space"].tap()
    app.buttons["Hide keyboard"].tap()
    let text = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",marker)).firstMatch
    XCTAssertTrue(text.waitForExistence(timeout:10))
    let committed = text.label
    XCTAssertTrue(committed.hasSuffix(" "))
    capture("review112507-document-typed-committed")
    app.buttons["Undo"].tap()
    XCTAssertTrue(NSPredicate(format:"label == %@",String(committed.dropLast())).evaluate(with:text))
    capture("review112507-document-undo-last-space")
    app.buttons["Redo"].tap()
    let restored = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@",committed), object:text)
    XCTAssertEqual(XCTWaiter.wait(for:[restored],timeout:10),.completed)
    capture("review112507-document-redo-restored")
    app.buttons["Done"].tap()
    XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout:15))
    app.buttons["Back"].tap()
    app.terminate(); app.activate()
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:40))
    let guide = app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Smart Document Guide.musedoc\nDocuments")).firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout:15)); guide.tap()
    XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout:20))
    for _ in 0..<40 {
      if text.exists { break }
      let body = app.scrollViews.allElementsBoundByIndex.first { $0.frame.height > 200 && $0.frame.minY > 150 }
      XCTAssertNotNil(body); body!.swipeUp()
    }
    XCTAssertTrue(text.waitForExistence(timeout:10))
    XCTAssertEqual(text.label,committed)
    capture("review112507-document-reopened-persisted")
  }
  func test18NotificationRefusalAndSettingsLink() throws {
    if app.buttons["Back"].exists { app.buttons["Back"].tap() }
    let account = app.staticTexts.matching(NSPredicate(format:"label == %@","Account")).firstMatch
    XCTAssertTrue(account.waitForExistence(timeout:20)); account.tap()
    let row = app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Notifications\n")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout:10)); row.tap()
    let toggle = app.switches.firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout:10)); XCTAssertEqual(toggle.value as? String,"0")
    capture("review112507-notifications-default-off")
    toggle.tap()
    XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout:10))
    app.buttons["Cancel"].tap()
    XCTAssertEqual(toggle.value as? String,"0")
    let system = XCUIApplication(bundleIdentifier:"com.apple.springboard")
    XCTAssertFalse(system.alerts.firstMatch.exists)
    toggle.tap(); app.buttons["Continue"].tap()
    let prompt = system.alerts.firstMatch
    XCTAssertTrue(prompt.waitForExistence(timeout:15))
    let shot = XCTAttachment(screenshot:system.screenshot()); shot.name="review112507-native-notification-dialog"; shot.lifetime = .keepAlways; add(shot)
    print("SYSTEM_NOTIFICATION_UI_BEGIN\n\(prompt.debugDescription)\nSYSTEM_NOTIFICATION_UI_END")
    prompt.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","Don")).firstMatch.tap()
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","Notifications are off")).firstMatch.waitForExistence(timeout:15))
    capture("review112507-notification-refusal")
    app.buttons["Open system settings"].tap()
    let settings = XCUIApplication(bundleIdentifier:"com.apple.Preferences")
    XCTAssertTrue(settings.wait(for:.runningForeground,timeout:15))
    let attachment = XCTAttachment(screenshot:settings.screenshot()); attachment.name="review112507-system-notification-settings"; attachment.lifetime = .keepAlways; add(attachment)
    print("SYSTEM_NOTIFICATION_SETTINGS_BEGIN\n\(settings.debugDescription)\nSYSTEM_NOTIFICATION_SETTINGS_END")
  }

  func test20OpenPresentationEditor() throws {
    app.buttons["Back"].tap()
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:15))
    app.staticTexts["Home"].firstMatch.tap()
    let sample = app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Introduction.pptx\n")).firstMatch
    XCTAssertTrue(sample.waitForExistence(timeout:20)); sample.tap()
    XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout:30))
    capture("review112507-pptx-editor-open")
  }

  func test21ActivatePresentationTitleEditing() throws {
    XCTAssertTrue(app.buttons["Save (Ctrl+S)"].waitForExistence(timeout:15))
    app.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:110,dy:470)).doubleTap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:15))
    capture("review112507-pptx-title-editing")
  }

  func test22EditPresentationAndExerciseTouchHistory() throws {
    let editor = app.textViews.matching(NSPredicate(format:"value CONTAINS %@","OpenMuse")).firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout:10))
    editor.typeText(" QA112506")
    XCTAssertTrue((editor.value as? String ?? "").contains("QA112506"))
    capture("review112507-pptx-title-typed")
    app.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:350,dy:430)).tap()
    let undo = app.buttons["Undo"]
    let canUndo = XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == true"),object:undo)
    XCTAssertEqual(XCTWaiter.wait(for:[canUndo],timeout:15),.completed)
    capture("review112507-pptx-change-committed")
    undo.tap()
    let redo = app.buttons["Redo"]
    let canRedo = XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == true"),object:redo)
    XCTAssertEqual(XCTWaiter.wait(for:[canRedo],timeout:10),.completed)
    capture("review112507-pptx-after-touch-undo")
    redo.tap()
    XCTAssertTrue(undo.isEnabled)
    let save = app.buttons["Save (Ctrl+S)"]
    XCTAssertTrue(save.isEnabled); save.tap()
    let saved = XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == false"),object:save)
    XCTAssertEqual(XCTWaiter.wait(for:[saved],timeout:20),.completed)
    capture("review112507-pptx-touch-save-complete")
  }

  func test23PresentationReopenPreservesSavedText() throws {
    if app.buttons["Back"].exists { app.buttons["Back"].tap() }
    app.terminate(); app.activate()
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:40))
    let sample=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Introduction.pptx\n")).firstMatch
    XCTAssertTrue(sample.waitForExistence(timeout:20)); sample.tap()
    XCTAssertTrue(app.buttons["Save (Ctrl+S)"].waitForExistence(timeout:40))
    XCTAssertTrue(app.staticTexts["Slide 1 of 4"].waitForExistence(timeout:30))
    let title = app.coordinate(withNormalizedOffset:CGVector(dx:0,dy:0)).withOffset(CGVector(dx:110,dy:470))
    title.tap(); title.doubleTap()
    let editor=app.textViews.matching(NSPredicate(format:"value CONTAINS %@","QA112506")).firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout:15))
    XCTAssertTrue((editor.value as? String ?? "").contains("OpenMuse QA112506"))
    capture("review112507-pptx-reopened-saved-title")
  }

  func test24ShowReopenedDocumentMarker() throws {
    app.buttons["Back"].tap()
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:20))
    app.staticTexts["Home"].firstMatch.tap()
    let guide=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Smart Document Guide.musedoc\nDocuments")).firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout:15)); guide.tap()
    XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout:20))
    let marker=app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","Qaiosreviewed")).firstMatch
    for _ in 0..<40 {
      if marker.exists && marker.frame.minY > 195 && marker.frame.maxY < 760 && marker.frame.height > 0 { break }
      let body=app.scrollViews.allElementsBoundByIndex.first { $0.frame.height>200 && $0.frame.minY>150 }
      XCTAssertNotNil(body); body!.swipeUp()
    }
    XCTAssertTrue(marker.exists); XCTAssertGreaterThan(marker.frame.height,0)
    XCTAssertGreaterThan(marker.frame.minY,195); XCTAssertLessThan(marker.frame.maxY,760)
    capture("review112507-document-reopened-marker-visible")
  }

  func test25ChooseChineseAndMainland() throws {
    if !app.buttons["中文"].exists {
      XCTAssertTrue(app.buttons["United States"].waitForExistence(timeout:30))
      app.buttons["English"].tap()
    }
    XCTAssertTrue(app.buttons["中文"].waitForExistence(timeout:10)); app.buttons["中文"].tap()
    XCTAssertTrue(app.buttons["继续"].waitForExistence(timeout:10))
    capture("review112507-mainland-region-picker-chinese")
  }

  func test26MainlandExplicitConsentAndChineseDocument() throws {
    XCTAssertFalse(app.buttons["继续"].isEnabled)
    app.buttons["中国"].tap(); app.buttons["继续"].tap()
    let accept=app.buttons["同意并继续"]
    XCTAssertTrue(accept.waitForExistence(timeout:15))
    let check=app.switches.firstMatch
    XCTAssertEqual(check.value as? String,"0"); XCTAssertFalse(accept.isEnabled)
    app.buttons["暂不同意"].tap()
    app.terminate(); app.activate()
    XCTAssertTrue(accept.waitForExistence(timeout:20))
    XCTAssertEqual(check.value as? String,"0"); XCTAssertFalse(accept.isEnabled)
    capture("review112507-cn-consent-unchecked-after-refusal")
    check.tap(); accept.tap()
    XCTAssertTrue(app.staticTexts["首页"].waitForExistence(timeout:40))
    capture("review112507-cn-home")
  }
  func test27MainlandNotificationAuthorizationAllowed() throws {
    app.staticTexts["我的"].tap()
    let row=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","通知\n")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout:15)); row.tap()
    let toggle=app.switches.firstMatch
    XCTAssertEqual(toggle.value as? String,"0"); toggle.tap()
    app.buttons["继续"].tap()
    let system=XCUIApplication(bundleIdentifier:"com.apple.springboard")
    let prompt=system.alerts.firstMatch
    XCTAssertTrue(prompt.waitForExistence(timeout:15))
    prompt.buttons["Allow"].tap()
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","已允许")).firstMatch.waitForExistence(timeout:15))
    XCTAssertEqual(toggle.value as? String,"1")
    capture("review112507-cn-notifications-allowed")
    toggle.tap(); XCTAssertEqual(toggle.value as? String,"0")
    capture("review112507-cn-notifications-disabled")
  }

  func test28MainlandSpeechModelDownload() throws {
    app.buttons["返回"].tap()
    app.staticTexts["本地语音模型"].tap()
    XCTAssertTrue(app.buttons["下载模型"].waitForExistence(timeout:10))
    app.buttons["下载模型"].tap()
    XCTAssertTrue(app.buttons["移除下载"].waitForExistence(timeout:180))
    XCTAssertTrue(app.otherElements.matching(NSPredicate(format:"label CONTAINS %@","可离线使用")).firstMatch.exists)
    capture("review112507-cn-speech-real-download-ready")
  }
  func test29CandidateNativeMicrophoneRefusal() throws {
    app.buttons["返回"].tap(); app.staticTexts["任务"].tap()
    let draft=app.textFields.firstMatch
    XCTAssertTrue(draft.waitForExistence(timeout:15)); draft.tap()
    draft.typeText("QA112506 CN microphone draft")
    app.buttons["切换到语音输入"].tap()
    let system=XCUIApplication(bundleIdentifier:"com.apple.springboard")
    XCTAssertFalse(system.alerts.firstMatch.exists)
    app.staticTexts["按住说话"].press(forDuration:1.2)
    let permission=system.alerts.firstMatch
    XCTAssertTrue(permission.waitForExistence(timeout:15))
    XCTAssertTrue(permission.staticTexts.matching(NSPredicate(format:"label CONTAINS[c] %@","microphone")).firstMatch.exists)
    XCTAssertFalse(app.buttons["暂不使用"].exists); XCTAssertFalse(app.buttons["Not now"].exists)
    let screenshot=XCTAttachment(screenshot:system.screenshot()); screenshot.name="review112507-native-microphone-dialog"; screenshot.lifetime = .keepAlways; add(screenshot)
    permission.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","Don")).firstMatch.tap()
    app.buttons["切换到键盘输入"].tap()
    XCTAssertTrue((draft.value as? String ?? "").contains("QA112506 CN microphone draft"))
    draft.tap(); draft.typeText(" still editable")
    XCTAssertTrue((draft.value as? String ?? "").contains("still editable"))
    capture("review112507-cn-microphone-refusal-draft-retained")
  }

  func test30MainlandSmartDocumentLocalizedAndSaved() throws {
    app.staticTexts["首页"].tap()
    let guide=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse 智能文档使用指南.musedoc\n")).firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout:20)); guide.tap()
    XCTAssertTrue(app.buttons["编辑"].waitForExistence(timeout:20))
    XCTAssertFalse(app.buttons["Edit"].exists)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","已保存到本机")).firstMatch.exists)
    capture("review112507-cn-document-title-localized")
    app.buttons["编辑"].tap()
    let marker="Qacndoc"
    app.buttons["Return"].firstMatch.tap()
    for letter in marker { app.keys.matching(NSPredicate(format:"label ==[c] %@",String(letter))).firstMatch.tap() }
    app.keys["space"].tap(); app.buttons["收起键盘"].tap()
    let text=app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",marker)).firstMatch
    XCTAssertTrue(text.waitForExistence(timeout:10))
    let before=text.label
    app.buttons["完成"].tap(); XCTAssertTrue(app.buttons["编辑"].waitForExistence(timeout:15))
    app.buttons["返回"].tap(); app.terminate(); app.activate()
    XCTAssertTrue(app.staticTexts["首页"].waitForExistence(timeout:40))
    XCTAssertTrue(guide.waitForExistence(timeout:20)); guide.tap()
    XCTAssertTrue(app.buttons["编辑"].waitForExistence(timeout:20))
    for _ in 0..<40 {
      if text.exists && text.frame.minY>195 && text.frame.maxY<760 && text.frame.height>0 { break }
      let body=app.scrollViews.allElementsBoundByIndex.first { $0.frame.height>200 && $0.frame.minY>150 }
      XCTAssertNotNil(body); body!.swipeUp()
    }
    XCTAssertTrue(text.exists); XCTAssertEqual(text.label,before)
    capture("review112507-cn-document-reopened-marker-visible")
  }

  func test36CaptureCleanStoreScreens() throws {
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:20))
    capture("store112507-en-home")
    let guide=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Smart Document Guide.musedoc\nDocuments")).firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout:15)); guide.tap()
    XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout:20))
    capture("store112507-en-smart-document")
    app.buttons["Back"].tap()
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:20))
    let sample=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Introduction.pptx\n")).firstMatch
    XCTAssertTrue(sample.waitForExistence(timeout:15)); sample.tap()
    XCTAssertTrue(app.staticTexts["Slide 1 of 4"].waitForExistence(timeout:40))
    capture("store112507-en-presentation")
    app.buttons["Back"].tap()
    XCTAssertTrue(app.staticTexts["Account"].firstMatch.waitForExistence(timeout:20)); app.staticTexts["Account"].firstMatch.tap()
    app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Notifications\n")).firstMatch.tap()
    XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout:10))
    capture("store112507-en-notifications")
  }

  func test37IPadEnglishDocumentControlsAndInput() throws {
    if app.buttons["Back"].exists { app.buttons["Back"].tap() }
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:20))
    capture("store112507-ipad-en-home")
    let guide=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Smart Document Guide.musedoc\nDocuments")).firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout:15)); guide.tap()
    XCTAssertTrue(app.buttons["Block type"].waitForExistence(timeout:20))
    XCTAssertTrue(app.buttons["Undo"].exists); XCTAssertFalse(app.buttons["块类型"].exists)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","Saved on this device")).firstMatch.exists)
    capture("store112507-ipad-en-smart-document")
    let paragraph=app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","Smart Documents, presentations and connected tasks.")).firstMatch
    XCTAssertTrue(paragraph.waitForExistence(timeout:10)); paragraph.tap()
    capture("review112507-ipad-input-target")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:15))
  }

  func test39IPadRemainingStoreScreens() throws {
    app.buttons["Back"].tap()
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:20))
    let sample=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Introduction.pptx\n")).firstMatch
    XCTAssertTrue(sample.waitForExistence(timeout:15));sample.tap()
    XCTAssertTrue(app.staticTexts["Slide 1 of 4"].waitForExistence(timeout:40))
    capture("store112507-ipad-en-presentation")
    app.buttons["Back"].tap()
    XCTAssertTrue(app.staticTexts["Account"].firstMatch.waitForExistence(timeout:20));app.staticTexts["Account"].firstMatch.tap()
    app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Notifications\n")).firstMatch.tap()
    XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout:10))
    capture("store112507-ipad-en-notifications")
  }

  func test40VerifyIPadTypedTextAfterColdRestart() throws {
    if app.buttons["Back"].exists { app.buttons["Back"].tap() }
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:20))
    app.terminate();app.activate()
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:40))
    let guide=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Smart Document Guide.musedoc\nDocuments")).firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout:20));guide.tap()
    XCTAssertTrue(app.buttons["Block type"].waitForExistence(timeout:20))
    let marker=app.staticTexts.matching(NSPredicate(format:"label CONTAINS[c] %@","Qapadsaved")).firstMatch
    XCTAssertTrue(marker.waitForExistence(timeout:15))
    capture("review112507-ipad-cold-restart-text-retained")
  }
  func test41RefreshAndCaptureRenderedEnglishStoreScreens() throws {
    app.terminate(); app.activate()
    if app.buttons["Back"].exists { app.buttons["Back"].tap() }
    XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout:30))
    app.staticTexts["Home"].firstMatch.tap()
    XCTAssertFalse(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","A service configuration update is ready")).firstMatch.exists)
    let prefix = app.windows.firstMatch.frame.width > 700 ? "store112507-ipad-en-" : "store112507-en-"
    capture(prefix+"home-final")
    let guide=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Smart Document Guide.musedoc\nDocuments")).firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout:20)); guide.tap()
    XCTAssertTrue((app.windows.firstMatch.frame.width > 700 ? app.buttons["Block type"] : app.buttons["Edit"]).waitForExistence(timeout:20))
    capture(prefix+"smart-document-final")
    app.buttons["Back"].tap()
    let sample=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse Introduction.pptx\n")).firstMatch
    XCTAssertTrue(sample.waitForExistence(timeout:20)); sample.tap()
    XCTAssertTrue(app.staticTexts["Slide 1 of 4"].waitForExistence(timeout:40))
    let opening = app.staticTexts["Opening…"]
    let loaded=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:opening)
    XCTAssertEqual(XCTWaiter.wait(for:[loaded],timeout:40),.completed)
    XCTAssertTrue(app.staticTexts["Slide 1 of 4"].exists)
    capture(prefix+"presentation-final")
    app.buttons["Back"].tap(); app.staticTexts["Account"].firstMatch.tap()
    app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","Notifications\n")).firstMatch.tap()
    XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout:15))
    capture(prefix+"notifications-final")
  }

  func test44CaptureChineseStoreScreens() throws {
    if app.buttons["返回"].exists { app.buttons["返回"].tap() }
    if app.staticTexts["首页"].firstMatch.exists { app.staticTexts["首页"].firstMatch.tap() }
    XCTAssertTrue(app.staticTexts["首页"].firstMatch.waitForExistence(timeout:30))
    app.terminate();app.activate()
    XCTAssertTrue(app.staticTexts["首页"].firstMatch.waitForExistence(timeout:30))
    let prefix=app.windows.firstMatch.frame.width > 700 ? "store112507-ipad-zh-" : "store112507-zh-"
    capture(prefix+"home")
    let guide=app.otherElements.matching(NSPredicate(format:"label BEGINSWITH %@","OpenMuse 智能文档使用指南.musedoc\n")).firstMatch
    XCTAssertTrue(guide.waitForExistence(timeout:20));guide.tap()
    XCTAssertTrue((app.windows.firstMatch.frame.width > 700 ? app.buttons["块类型"] : app.buttons["编辑"]).waitForExistence(timeout:20))
    capture(prefix+"smart-document")
    app.buttons["返回"].tap()
    let sample=app.otherElements.matching(NSPredicate(format:"label CONTAINS %@",".pptx\n")).firstMatch
    XCTAssertTrue(sample.waitForExistence(timeout:20));sample.tap()
    XCTAssertTrue(app.staticTexts["幻灯片 1 / 4"].waitForExistence(timeout:40))
    let loaded=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:app.staticTexts.matching(NSPredicate(format:"label IN %@",["Opening…","正在打开…","打开中…"])).firstMatch)
    XCTAssertEqual(XCTWaiter.wait(for:[loaded],timeout:40),.completed)
    capture(prefix+"presentation")
    app.buttons["返回"].tap();app.staticTexts["我的"].tap()
    app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@","通知\n")).firstMatch.tap()
    XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout:15))
    capture(prefix+"notifications")
  }

}
