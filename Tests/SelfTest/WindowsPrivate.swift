#if os(Windows)
    import Foundation
    @testable import DiveKit

    /// Private windows are told by what Chrome 150 writes on its profile button in each of its languages, and by Firefox's own mark.
    func privateWindowChecks() {
        for name in [
            "Anonimni način", "Anonimno", "Anonymní", "Anônima", "Dirisha fiche", "Gizli mod", "In incognito", "Incognito", "Incògnit", "Incógnito",
            "Inkognito", "Inkognito režimas", "Inkognitó", "Navegação anónima", "Navigation privée", "Samaran", "Ανώνυμη περιήγηση", "Без архивирања",
            "Вікно в режимі анонімного перегляду", "Окно в режиме инкогнито", "אנונימי", "حالت ناشناس", "نافذة واحدة للتصفُّح المتخفي", "پوشیدگی", "गुप्त",
            "ছদ্মবেশী মোড", "છૂપો મોડ", "மறைநிலைச் சாளரம்", "అజ్ఞాతం", "ಅಜ್ಞಾತ", "അദൃശ്യ മോഡ്", "ไม่ระบุตัวตน", "ማንነት የማያሳውቅ", "Ẩn danh", "„Инкогнито“", "シークレット", "无痕模式", "無痕視窗", "시크릿 모드",
        ] {
            check(PrivateWindows.isPrivate(button: name, ofChrome: true), "an Incognito window that says \(name)")
        }
        check(PrivateWindows.isPrivate(button: "Incognito (2)", ofChrome: true), "several of them")
        for name in ["You", "Work", "Privat", "Privé", "Paris", "Person 1", "Vous", "仕事", "Личный", "", "Tor Hansen"] {
            check(!PrivateWindows.isPrivate(button: name, ofChrome: true), "an ordinary profile called \(name)")
        }
        check(PrivateWindows.isPrivate(button: "Private", ofChrome: false), "Brave's own word")
        check(PrivateWindows.isPrivate(app: "308046B0AF4A39CB;PrivateBrowsingAUMID") && !PrivateWindows.isPrivate(app: "308046B0AF4A39CB"), "Firefox")
    }
#else
    func privateWindowChecks() {}
#endif
