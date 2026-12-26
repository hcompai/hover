import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

// Self-tests for the Holo path (no network, no input events). Run: scripts/test.sh

ToolSandbox.serveIfAsked()
#if os(Windows)
    if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--hear" { exit(await hear(URL(fileURLWithPath: CommandLine.arguments[2]))) }
    if CommandLine.arguments.dropFirst() == ["--look"] { exit(lookAround()) }
    if CommandLine.arguments.dropFirst() == ["--weigh"] { exit(await weigh()) }
    if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--update" {
        exit(update(URL(fileURLWithPath: CommandLine.arguments[2]), over: CommandLine.arguments[3]))
    }
#endif

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: String, file: String = #file, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("✗ \(what)  (\((file as NSString).lastPathComponent):\(line))") }
}

#if os(Windows)
    let onWindows = true
#else
    let onWindows = false
#endif

/// The apps that these sentences name, or ones that every PC has.
func withAppsHere(_ text: String) -> String {
    #if os(Windows)
        return text.replacingOccurrences(of: "Safari", with: "Notepad").replacingOccurrences(of: "Notes", with: "Paint")
    #else
        return text
    #endif
}

/// Commands and events are dropped, even without a stand-in of the test's own.
@MainActor func noInputChecks() async {
    var dropped: [String] = []
    InputDriver.reached = { dropped.append($0) }
    defer { InputDriver.reached = onlyHere }
    let frame = Frame(jpeg: Data(), pixelSize: .zero, bounds: .zero, displayID: 0)
    let batch = await Agent().executor.run(["move 1,1"], on: frame, step: 0)
    check(batch.failed && dropped == ["move 1,1"], "a command is dropped: \(dropped)")
    try? await InputDriver().click()
    check(dropped.count == 3, "so are the press and the release of a click sent without the executor: \(dropped)")
    dropped = []
    let input = InputDriver()
    try? await input.click(holding: ["shift"])
    let mouse = ["event \(CGEventType.leftMouseDown.rawValue)", "event \(CGEventType.leftMouseUp.rawValue)"]
    check(
        dropped.count == 4 && Array(dropped.dropFirst().prefix(2)) == mouse && !input.holdsAnything,
        "a held key goes down before the click and up after it: \(dropped)")
}

// The tests run on somebody's Mac: a command or an event that would reach it is dropped, and fails.
let onlyHere: (String) -> Void = { check(false, "a self-test reached the Mac: \($0)") }
InputDriver.reached = onlyHere
await noInputChecks()

// One function per area, in this order: each file holds an area's checks.
await modelPoolChecks()
await madeToolChecks()
localEyeChecks()
await reflexChecks()
watchChecks()
await vaultStorageChecks()
await serverChecks()
await signInChecks()
await voiceConnectionChecks()
await voiceDownloadChecks()
await speechLinkChecks()
termsChecks()
notebookChecks()
toggleChecks()
await recordingChecks()
await requestEvidenceChecks()
await targetEvidenceChecks()
await lineBreakChecks()
smallNumberChecks()
dateFieldChecks()
pageTypingChecks()
await backgroundRequestChecks()
backgroundTurnChecks()
await languagePolicyChecks()
languageChecks()
await spokenAnswerChecks()
await reasoningChecks()
await contentSafetyChecks()
await retryChecks()
await streamParserChecks()
await toolTranslationChecks()
await volumeChecks()
await localIntentsChecks()
await instantCommandsChecks()
await keyboardLayoutChecks()
captionChecks()
answerMarkdownChecks()
await browserChecks()
tabChecks()
await displaysChecks()
await settlingChecks()
await imageBudgetChecks()
await historyRecordChecks()
screenMemoryChecks()
await screenTextChecks()
await gateChecks()
humanCheckWords()
humanCheckPages()
await humanCheckTasks()
await interjectionChecks()
touchChecks()
orbPlaceChecks()
await pointerPathChecks()
await touchPauseChecks()
await riskJudgeChecks()
await guardrailChecks()
await voiceGateChecks()
await clickGuardChecks()
await orderChecks()
await sendRuleChecks()
await consentChecks()
await lookOnlyChecks()
await copyPasteChecks()
pageTableChecks()
await spreadsheetChecks()
finderChecks()
await diagramsChecks()
pixelArtChecks()
await requestRoutingChecks()
await readingChecks()
await domainLabelsChecks()
await holdLimitChecks()
await checkerEvidenceChecks()
await reportChecks()
await finalActionChecks()
await caretOrDigitChecks()
await playButtonChecks()
await domainIndependentChecks()
windowsReleaseChecks()
privateWindowChecks()

print(failures == 0 ? "✓ \(checks) checks passed" : "✗ \(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
