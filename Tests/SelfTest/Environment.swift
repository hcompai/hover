import AppKit
import AVFAudio
import CoreVideo
import Foundation
@testable import DiveKit

// MARK: browser
@MainActor func browserChecks() async {

    check(Browser.isBrowser("Safari") && Browser.isBrowser("Google Chrome") && !Browser.isBrowser("Slack"), "browser names")
    check(Browser.url("youtube.com")?.absoluteString == "https://youtube.com" && Browser.url("the weather") == nil, "url normalization")
    if let mine = Browser.defaultName() {
        check(Browser.substitute("Safari", request: "launch YouTube") == (mine.lowercased() == "safari" ? nil : mine), "Safari becomes \(mine)")
        check(Browser.substitute("Safari", request: "open Safari") == nil, "Safari when the user names it")
        check(LocalIntent.match("open the browser")?.line == "open " + mine, "open the browser → \(mine)")
    }
}

// MARK: displays and the user's setup
@MainActor func displaysChecks() async {

    do {
        let main = Displays.Info(id: 1, frame: CGRect(x: 0, y: 0, width: 1710, height: 1107), main: true)
        let right = Displays.Info(id: 2, frame: CGRect(x: 1710, y: -200, width: 2560, height: 1440), main: false)
        let both = [main, right]
        check(Displays.display(for: CGRect(x: 1600, y: 100, width: 900, height: 700), among: both) == 2, "a window mostly on the right display")
        check(Displays.display(for: CGRect(x: 120, y: 60, width: 1000, height: 940), among: both) == 1, "a window on the main display")
        check(Displays.display(for: CGRect(x: 5000, y: 5000, width: 10, height: 10), among: both) == nil, "off every display")
        let text = Displays.describe(shown: 1, displays: both, apps: [1: ["Google Chrome"], 2: ["Slack", "Notion"]]) ?? ""
        check(text.contains("Display 2 (2560x1440, right): Slack, Notion") && text.contains("look_at_display"), "display map: \(text)")
        check(Displays.describe(shown: 1, displays: [main], apps: [:]) == nil, "one display: no map")
    }
    check(HoloTools.translate(name: "look_at_display", args: ["display": 2]).display == 2, "look_at_display")
    check(HoloTools.translate(name: "hotkey", args: ["keys": "cmd+q"]).risky?.label == "Quit the app", "cmd+q is risky")
    check(HoloTools.translate(name: "hotkey", args: ["keys": "Command+W"]).risky != nil, "cmd+w is risky")
    check(HoloTools.translate(name: "hotkey", args: ["keys": "cmd+l"]).risky == nil, "cmd+l is not")
    check(Agent.isCorrection("no, the other window") && Agent.isCorrection("rather lower down") && Agent.isCorrection("actually use Chrome"), "corrections")
    check(!Agent.isCorrection("open Slack and read my messages") && !Agent.isCorrection("play chess"), "new tasks")
    check(Agent.aboutWindows("arrange my windows") && !Agent.aboutWindows("play chess"), "window requests")

    // Hidden websites: the short list and its subdomains, a browser's password page, nothing that only looks like one.
    do {
        func hides(_ address: String) -> Bool { HiddenSites.hides(address, in: HiddenSites.sensitive) }
        check(
            ["https://mabanque.bnpparibas/fr", "www.impots.gouv.fr", "HTTPS://WWW.Ameli.fr/assure", "my.1password.eu"].allSatisfy(hides),
            "sensitive sites, as a full address or as an address bar shows it")
        check(["chrome://password-manager/passwords", "edge://wallet/passwords", "about:logins"].allSatisfy(hides), "a browser's password pages")
        check(
            ![
                "https://www.google.com/search?q=doctolib.fr", "https://notdoctolib.fr", "https://doctolib.fr.example.com",
                "doctolib rendez-vous", "", "about:blank",
            ].contains(where: hides), "other pages")
        check(HiddenSites.hides("https://a.example.com", in: ["example.com"]) && !hides("https://a.example.com"), "a site the user adds")
    }
    // Private windows, by their titles as Safari, Chrome, Edge and Firefox wrote them on macOS 26.
    check(
        [
            "Example Domains, Private Browsing", "Page de démarrage, navigation privée", "Startseite, „Privates Surfen“", "スタートページ、プライベートブラウズ",
            "Example Domains - Google Chrome (Incognito)", "Example Domains - Google Chrome (Navigation privée)", "(ja) - Google Chrome（シークレット モード）",
            "Example Domains - Microsoft Edge (InPrivate)", "Example Domains — Private Browsing",
            "Example Domain - [InPrivate] - Microsoft\u{200b} Edge", "Example and 2 more pages - [InPrivate] - Microsoft\u{200b} Edge",
        ].allSatisfy(HiddenWindows.isPrivate), "private windows")
    check(
        ![
            "Example Domain", "Example Domain - Google Chrome", "Example - Google Chrome - Work (H)", "Page - Google Chrome – Profil 1",
            "How private browsing works - Google Chrome", "Report (final) - Microsoft Edge", "",
        ].contains(where: HiddenWindows.isPrivate), "ordinary windows")
    func failed(_ error: AXError) -> Any {
        var error = error
        return AXValueCreate(.axError, &error)!
    }
    check(
        HiddenWindows.unreadable(failed(.cannotComplete)) && !HiddenWindows.unreadable(failed(.noValue)) && !HiddenWindows.unreadable("Inbox"),
        "a page that cannot be read is not a window without a page")
    // Chrome still gives the empty tab's address while the page that was opened is drawn: its address bar has the right one.
    check(
        HiddenWindows.address(page: "chrome://newtab/", bar: "boursobank.com") == "boursobank.com"
            && HiddenWindows.address(page: "", bar: "https://www.paypal.com/signin") == "https://www.paypal.com/signin"
            && HiddenWindows.address(page: "https://www.boursobank.com/", bar: "wikipedia.org") == "https://www.boursobank.com/",
        "a sensitive page is known by the page's address or the address bar's")
    check(
        HiddenWindows.address(page: "https://example.com/", bar: nil) == "https://example.com/"
            && HiddenWindows.address(page: "chrome://newtab/", bar: "is paypal.com safe") == "chrome://newtab/"
            && HiddenWindows.address(page: "", bar: "example.com").isEmpty, "other pages keep theirs")
    check(
        AppLauncher.fit("Passwords", "word") == nil && AppLauncher.fit("Xcode", "code") == nil && AppLauncher.fit("Microsoft Word", "word") == 1
            && AppLauncher.fit("Visual Studio Code", "studiocode") == 1 && AppLauncher.fit("zoom.us", "zoom") == 2
            && AppLauncher.fit("Google Chrome", "chro") == 3 && AppLauncher.fit("Notes", "notes") == 0, "an app is found by its words")

    // Hidden apps: password managers out of the box, matched by bundle ID, never typed into blind.
    do {
        check(
            HiddenApps.hides("com.1password.1password", in: HiddenApps.passwordManagers)
                && HiddenApps.hides("com.apple.passwords", in: HiddenApps.passwordManagers),
            "password managers are hidden by default, whatever the case")
        check(
            !HiddenApps.hides("com.apple.Safari", in: HiddenApps.passwordManagers) && !HiddenApps.hides(nil, in: HiddenApps.passwordManagers),
            "other apps are not")
        check(
            Agent.typesBlind("write", lines: ["type hello"]) && Agent.typesBlind("hotkey", lines: ["confirm 2500 500,500 Delete", "press cmd+delete"]),
            "keys go to the app in front")
        check(
            !Agent.typesBlind("write", lines: ["click 500,300", "type hello"]) && !Agent.typesBlind("open_app", lines: ["open Notes"]),
            "a click on a visible field, or another app, is fine")
    }

    // An address with a private window in front: a new ordinary window takes it, or nothing is typed.
    do {
        var windows = ["a private page"] as [String?], opened = 0
        func front() -> String? { windows.count > 1 ? windows.removeFirst() : windows[0] }
        func leaves(_ seen: [String?]) async -> Result<Bool, Error> {
            windows = seen; opened = 0
            do { return .success(try await Executor.leavesHidden(front, pause: 0) { opened += 1 }) } catch { return .failure(error) }
        }
        if case .success(false) = await leaves([nil]), opened == 0 {} else { check(false, "an ordinary window in front takes the address itself") }
        if case .success(true) = await leaves(["a private page", "a private page", nil]), opened == 1 {
        } else {
            check(false, "one new window, once it is there")
        }
        if case .failure(let error) = await leaves(["a private page"]), opened == 1, "\(error)".contains("Tell the user") {
        } else {
            check(false, "still private: nothing is typed, and the user is told")
        }
    }
}
