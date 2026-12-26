import AppKit
import ApplicationServices

/// What Hover never does without the user's yes: send, delete, buy, publish, share, change an account, install, accept terms,
/// call. The list, with what must not ask, is in docs/guardrails.md.
///
/// Code reads an action before it runs: free, to ask about, or unsure. When unsure, Holo looks at the screen around it
/// (`RiskJudge`), and no usable verdict means asking. Word lists only decide what is worth that look: they never let go of
/// something the app or the place already tells.
public enum ActionGate {
    public enum Effect: String, CaseIterable, Sendable {
        case none, send, delete, buy, publish, share, account, install, accept, call
        /// Only the user passes such a check (HumanCheck): there is nothing to agree to.
        case humanCheck = "human_check"
    }

    enum Reading: Equatable, Sendable {
        case free
        case asks(Effect)
        /// Holo judges it. `action`: what is about to happen, in the judge's words.
        case unsure(action: String)
    }

    // MARK: labels

    /// Words of controls worth a look, beside `HoloTools.isRisky` and `ClickGuard.confirms`: the rest of English and French, and the
    /// other languages of Hover's voices. Folded: no accents, "ø" is "o", "ł" is "l", "ß" is "ss".
    private static let words: Set<String> = Set(
        """
        discard trash bin empty clear wipe format merge deploy release invite share upgrade subscribe trial donate bid enroll register \
        deactivate password install run execute comment reply respond decline reject approve grant block call dial facetime answer terms vote refund \
        withdraw deposit invest trade sell schedule reserve rsvp restart commit push robot human verify member membership signup logout \
        signout
        vider corbeille jeter partager inviter abonner essai offrir encherir inscrire inscription deconnecter deconnexion installer \
        desinstaller executer commenter repondre refuser approuver bloquer signaler appeler appel decrocher participer redemarrer eteindre formater \
        fusionner deployer verser investir vendre voter programmer planifier adherer
        enviar envia eliminar borrar quitar vaciar papelera comprar compra pagar paga pago pedir pedido reservar suscribirse suscribete prueba \
        publicar compartir invitar instalar ejecutar aceptar acepto confirmar continuar guardar descartar llamar unirse contrasena cerrar responder \
        comentar transferir finalizar tramitar siguiente contratar
        excluir apagar remover esvaziar lixeira lixo encomendar assinar partilhar compartilhar convidar aceitar aceito salvar ligar senha sair \
        concluir avancar agendar
        invia inviare elimina cancella rimuovi svuota cestino acquista ordina ordine prenota abbonati prova pubblica condividi invita installa esegui \
        accetta accetto conferma continua salva scarta chiama partecipa esci rispondi commenta trasferisci bonifico avanti fine
        senden absenden abschicken loschen entfernen leeren papierkorb kaufen bestellen bezahlen zahlen zahlungspflichtig buchen reservieren \
        abonnieren abo testen veroffentlichen posten teilen freigeben einladen installieren ausfuhren akzeptieren zustimmen annehmen bestatigen \
        weiter fortfahren speichern sichern verwerfen anrufen beitreten teilnehmen kennwort passwort abmelden antworten kommentieren uberweisen \
        fertig ja
        verzenden verzend versturen verstuur stuur verwijderen verwijder wissen leegmaken prullenbak kopen koop betalen betaal boeken boek reserveren \
        abonneren proefperiode publiceren plaatsen delen uitnodigen installeren uitvoeren accepteren akkoord bevestigen doorgaan opslaan bewaar \
        weggooien bellen deelnemen wachtwoord uitloggen afmelden antwoorden reageren overmaken gereed voltooien
        wyslij usun skasuj oproznij kosz kup zamow zamawiam zaplac rezerwuj zarezerwuj subskrybuj opublikuj udostepnij zapros zainstaluj \
        uruchom akceptuj akceptuje zgadzam potwierdz kontynuuj dalej zapisz odrzuc zadzwon dolacz haslo wyloguj odpowiedz skomentuj przelej tak gotowe
        skicka radera papperskorg kop kopa bestall betala boka prenumerera publicera dela installera kor acceptera godkann bekrafta fortsatt spara \
        kasta ring delta anslut losenord svara kommentera overfor klar
        slett slet fjern papirkurv kjop kob bestill bestil betal abonner publiser udgiv del inviter installer kjor godta accepter bekreft bekraeft \
        fortsett fortsaet lagre gem kast kasser deltag passord adgangskode svar kommenter ferdig faerdig
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let phrases = [
        "sign up", "sign out", "log out", "log off", "turn off", "shut down", "close account", "close my account", "not a robot", "place bid", "go live",
        "se connecter", "mot de passe", "ta bort", "bjud in", "logga ut", "logg ut", "log ud", "cerrar sesion", "terminar sessao",
    ]

    /// Whether clicking what this names could be one of the effects above. True as well for a script whose words are not listed.
    static func mayMatter(_ label: String) -> Bool {
        if HoloTools.isRisky(label) || ClickGuard.confirms(label) { return true }
        if label.unicodeScalars.contains(where: { $0.properties.isAlphabetic && !isLatin($0) }) { return true }
        let said = fold(label).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        if said.contains(where: words.contains) { return true }
        let line = " " + said.joined(separator: " ") + " "
        return phrases.contains { line.contains(" \($0) ") }
    }

    /// The way out of a dialog.
    static func cancels(_ label: String) -> Bool {
        let ways: Set = [
            "cancel", "close", "back", "go back", "not now", "annuler", "fermer", "retour", "plus tard", "cancelar", "cerrar", "fechar", "volver", "voltar",
            "annulla",
            "chiudi", "indietro", "abbrechen", "schliessen", "zuruck", "annuleren", "sluiten", "terug", "anuluj", "zamknij", "wstecz", "avbryt", "stang",
            "lukk", "luk",
            "tilbage", "annuller", "help",
        ]
        return ways.contains(fold(label).trimmingCharacters(in: CharacterSet.alphanumerics.inverted))
    }

    private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x250 || (0x1E00...0x1EFF).contains(scalar.value) || (0x2C60...0x2C7F).contains(scalar.value) || (0xAB30...0xAB6F).contains(scalar.value)
            || (0xFB00...0xFB06).contains(scalar.value) || (0x2B0...0x2FF).contains(scalar.value) || [0xAA, 0xBA, 0x2122, 0x2139].contains(scalar.value)
    }

    static func fold(_ text: String) -> String {
        var t = text.lowercased().folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        for (from, to) in [("ø", "o"), ("ł", "l"), ("æ", "ae"), ("œ", "oe"), ("ß", "ss"), ("đ", "d")] { t = t.replacingOccurrences(of: from, with: to) }
        return t
    }

    /// A program that opens or runs with a double-click, by the name of its file.
    static func runs(_ name: String) -> Bool {
        #if os(Windows)
            let kinds =
                "exe|msi|msix|msixbundle|appx|appxbundle|appinstaller|bat|cmd|ps1|psm1|vbs|vbe|js|jse|wsf|wsh|hta|scr|pif|cpl|msc|reg|inf|jar|lnk|url|chm"
                + "|iso|img|vhd|vhdx|application|rdp|settingcontent-ms|library-ms|search-ms|py|pyw|sh"
            if name.range(of: #"\.(?:"# + kinds + #")\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        #endif
        return name.range(of: #"\.(?:pkg|mpkg|app|command|tool|sh|scpt|jar|workflow|terminal|exe)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The likely effect of a label, when nobody could judge it. It only words the question.
    static func guess(_ label: String) -> Effect? {
        let t = " " + fold(label).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") + " "
        func has(_ list: String) -> Bool { list.split(separator: " ").contains { t.contains(" \($0) ") } }
        if has("send envoyer envoie enviar envia invia inviare senden absenden verzenden verstuur wyslij skicka") { return .send }
        if has(
            "delete erase trash remove discard supprimer effacer corbeille eliminar borrar excluir apagar elimina cancella loschen verwijderen usun radera slett slet"
        ) {
            return .delete
        }
        if has(
            "buy pay order purchase checkout book payer acheter commander reserver comprar pagar acquista paga kaufen bestellen bezahlen kopen betalen kup betala"
        ) {
            return .buy
        }
        if has("publish post tweet comment publier poster commenter publicar pubblica veroffentlichen publiceren opublikuj publicera") { return .publish }
        if has("share invite partager inviter compartir partilhar condividi teilen freigeben delen udostepnij dela") { return .share }
        if has("install installer instalar installa installieren installeren zainstaluj installera") { return .install }
        return nil
    }

    // MARK: keys

    /// Where keys go, as macOS tells it.
    struct Focus: Equatable, Sendable {
        enum Kind: String, Sendable { case search, line, text, chat, button, terminal, unknown }
        var kind = Kind.unknown
        /// The field's or the button's name.
        var label = ""
        /// In a terminal, the line that return would run.
        var line = ""
        /// The button that return presses in this window.
        var defaultButton = ""
        var inDialog = false
        /// Every line break is return there, with shift or not.
        var oneLine = false
        var frame: CGRect?
        static let unknown = Focus()

        var described: String {
            let name = label.isEmpty ? "" : " “\(label.prefix(80))”"
            switch kind {
            case .button: return ", which presses the button\(name)"
            case .terminal: return ", in a terminal where the last line is “\(line.suffix(160))”"
            case .search, .line, .text, .chat: return ", with the field\(name) focused"
            case .unknown: return ""
            }
        }
    }

    private static func parse(_ line: String) -> (keys: [String], count: Int)? {
        guard case .success(.press(let keys, let count))? = CommandParser.parse(line) else { return nil }
        return (keys.map { alias[$0.lowercased()] ?? $0.lowercased() }, count)
    }
    private static let alias = [
        "command": "cmd", "meta": "cmd", "super": "cmd", "control": "ctrl", "option": "alt", "opt": "alt", "enter": "return", "backspace": "delete",
        "del": "delete", "forwarddelete": "delete", "forward_delete": "delete", "spacebar": "space",
    ]

    /// Whether these lines have a key, an address or a drag that can have an effect somewhere: the focus is read only then.
    static func matters(_ lines: [String]) -> Bool {
        lines.contains { line in
            guard case .success(let command)? = CommandParser.parse(line) else { return false }
            switch command {
            case .press: return parse(line).map { ["return", "space", "delete", "d", "#", "3", "s"].contains($0.keys.last ?? "") } ?? false
            case .type(let text), .typeReplacing(let text), .typeAppending(let text): return text.contains(where: \.isNewline)
            case .click, .drag, .url: return true
            default: return false
            }
        }
    }

    /// What one `press` line does there.
    static func key(_ line: String, in focus: Focus, mail: Bool) -> Reading {
        guard let (keys, _) = parse(line), let last = keys.last else { return .free }
        let held = Set(keys.dropLast())
        let action = "press " + keys.joined(separator: "+")
        let unsure = Reading.unsure(action: action + focus.described)
        let writes = [.search, .line, .text, .chat].contains(focus.kind)
        switch last {
        case "return" where held.isEmpty:
            switch focus.kind {
            case .search, .text: return .free
            case .chat: return .asks(.send)
            case .button: return focus.label.isEmpty || mayMatter(focus.label) ? unsure : .free
            case .terminal: return unsure
            case .line, .unknown:
                guard !focus.defaultButton.isEmpty else { return unsure }
                return mayMatter(focus.defaultButton) ? .unsure(action: action + ", which presses the button “\(focus.defaultButton.prefix(80))”") : .free
            }
        case "return" where !held.isDisjoint(with: ["cmd", "ctrl"]): return mail ? .asks(.send) : unsure
        case "space" where held.isEmpty:
            guard focus.kind == .button else { return .free }
            return focus.label.isEmpty || mayMatter(focus.label) ? unsure : .free
        case "delete" where held.contains("cmd"):
            // In a text it deletes to the start of the line; with shift, Finder empties the Trash.
            return writes && !held.contains("shift") ? .free : .asks(.delete)
        case "delete": return writes || focus.kind == .terminal ? .free : unsure
        case "d" where held == ["cmd", "shift"] && mail: return .asks(.send)
        case "d" where held == ["cmd"] && focus.inDialog: return unsure  // "Don't Save"
        #if os(Windows)
            case "d" where held == ["cmd"] && !writes: return unsure  // deletes files in the Explorer
            case "s" where held == ["alt"] && mail: return .asks(.send)
        #endif
        case "#" where mail && !writes, "3" where held == ["shift"] && mail && !writes: return .asks(.delete)
        default: return .free
        }
    }

    /// What the lines of a call do with its keys, in order. Once a key has moved the focus, nobody knows where the next one goes.
    /// `breaksLines`: a line break in a typed text is return there (LineBreak).
    static func keys(_ lines: [String], in focus: Focus, mail: Bool, breaksLines: Bool) -> Reading {
        var focus = focus
        for line in lines {
            if case .success(let command)? = CommandParser.parse(line) {
                switch command {
                case .type(let text), .typeReplacing(let text), .typeAppending(let text):
                    guard text.contains(where: \.isNewline), focus.oneLine || breaksLines else { continue }
                    let reading = key("press return", in: focus, mail: mail)
                    if reading != .free { return reading }
                case .press(let keys, _):
                    let reading = key(line, in: focus, mail: mail)
                    if reading != .free { return reading }
                    if keys.last?.lowercased() == "tab" { focus = Focus(inDialog: focus.inDialog) }
                default: continue
                }
            }
        }
        return .free
    }

    // MARK: addresses

    /// An address that acts by itself once opened. A page to read, a draft to write or a search is not one.
    static func address(_ text: String) -> Reading {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = address.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*(?=:)"#, options: .regularExpression).map { address[$0].lowercased() } ?? ""
        if ["tel", "facetime", "facetime-audio", "facetime-group", "sip", "sips", "callto", "zoommtg", "zoomus", "zoomphonecall", "webex", "wbx"].contains(
            scheme)
        {
            return .asks(.call)
        }
        if scheme == "msteams", address.contains("meetup-join") || address.contains("call") { return .asks(.call) }
        #if os(Windows)
            // Another computer's share gets the user's Windows password hash just by being opened.
            if address.hasPrefix("\\\\") || address.hasPrefix("//") { return .asks(.install) }
            if scheme == "file", !(URL(string: address)?.host ?? "").isEmpty { return .asks(.install) }
            // Any program can add a scheme that runs something: those known to open a page or a draft are free.
            let opens: Set = [
                "", "http", "https", "localhost", "file", "mailto", "spotify", "slack", "discord", "notion", "obsidian", "figma", "linear", "msteams",
                "ms-settings",
                "ms-windows-store", "microsoft-edge", "bingmaps", "ms-photos", "outlookcal", "onenote", "vscode", "zoommtg", "zoomus", "about",
            ]
            if !opens.contains(scheme) { return .asks(.install) }
        #endif
        if ["shortcuts", "javascript", "applescript", "itms-services", "x-apple.shortcuts"].contains(scheme) { return .asks(.install) }
        if scheme == "file" { return runs(address) ? .asks(.install) : .free }
        guard ["", "http", "https"].contains(scheme) || scheme == "localhost", let url = URL(string: address) else { return .free }
        let steps = url.path.split(separator: "/").map { $0.lowercased() }
        let values = (URLComponents(string: address)?.queryItems ?? []).filter {
            ["action", "op", "do", "cmd", "method", "_method"].contains($0.name.lowercased())
        }
        .compactMap { $0.value?.lowercased() }
        for step in steps + values {
            switch step {
            case "delete", "destroy", "remove", "purge", "delete_all": return .asks(.delete)
            case "logout", "log-out", "log_out", "signout", "sign-out", "sign_out", "unsubscribe", "deactivate": return .asks(.account)
            default: continue
            }
        }
        return .free
    }

    // MARK: drags

    /// Dropped on the Trash.
    static func isTrash(_ label: String?) -> Bool {
        let names: Set = [
            "trash", "bin", "corbeille", "papelera", "lixo", "lixeira", "reciclagem", "cestino", "papierkorb", "prullenbak", "prullenmand", "kosz",
            "papperskorgen",
            "papperskorg", "papirkurv", "papirkurven", "papelera de reciclaje", "ゴミ箱", "휴지통", "سلة المهملات", "रद्दी", "ट्रैश",
        ]
        let t = (label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return names.contains(fold(t)) || names.contains(t)
    }

    // MARK: the question

    /// What is about to happen, for the user.
    enum Deed: Equatable, Sendable {
        case click(String), press(String), type(String), drop, open(String)
    }

    /// The question and, under it, the exact action. The first may be Holo's, who read the screen; the second is always code's, so a page
    /// that talks Holo into a harmless question still shows what will be clicked.
    static func question(_ effect: Effect?, asked: String?, _ deed: Deed, app: String?, french: Bool) -> (text: String, detail: String) {
        (sound(asked) ?? plain(effect, french: french), detail(deed, app: app, french: french))
    }

    /// Holo's question, when it is one.
    static func sound(_ asked: String?) -> String? {
        guard let line = asked?.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces), line.count >= 6 else {
            return nil
        }
        guard let end = line.last, "?？؟".contains(end) else { return nil }
        return line.count <= 160 ? line : nil
    }

    private static func plain(_ effect: Effect?, french: Bool) -> String {
        switch effect {
        case .send: return french ? "Envoyer maintenant ?" : "Send this now?"
        case .delete: return french ? "Supprimer ?" : "Delete this?"
        case .buy: return french ? "Payer ou réserver ?" : "Pay for this, or book it?"
        case .publish: return french ? "Publier ?" : "Publish this?"
        case .share: return french ? "Changer qui y a accès ?" : "Change who has access to this?"
        case .account: return french ? "Modifier ce compte ou sa sécurité ?" : "Change this account or its security?"
        case .install: return french ? "Installer ou lancer ce logiciel ?" : "Install or run this software?"
        case .accept: return french ? "Accepter ces conditions ?" : "Accept these terms?"
        case .call: return french ? "Lancer ou rejoindre cet appel ?" : "Start or join this call?"
        case nil, .some(.none), .humanCheck:
            return french ? "Je ne sais pas si cela peut s’annuler. Continuer ?" : "I can’t tell whether this can be undone. Go ahead?"
        }
    }

    private static func detail(_ deed: Deed, app: String?, french: Bool) -> String {
        let place = app.map { french ? " dans \($0)" : " in \($0)" } ?? ""
        func name(_ text: String) -> String {
            let line = text.components(separatedBy: .newlines).joined(separator: " ")
            let short = line.count > 60 ? String(line.prefix(60)) + "…" : line
            return french ? "« \(short) »" : "“\(short)”"
        }
        switch deed {
        case .click(let label): return (french ? "Clic sur \(name(label))" : "Click on \(name(label))") + place
        case .press(let keys): return (french ? "Touche \(localWords(keys))" : "Press \(localWords(keys))") + place
        case .type(let text): return (french ? "Écrire \(name(text)) puis Entrée" : "Type \(name(text)), then return") + place
        case .drop: return french ? "Glisser vers la corbeille" : "Drag to the Trash"
        case .open(let address): return (french ? "Ouvrir " : "Open ") + name(address)
        }
    }

    /// What Holo is told.
    static let declined =
        "✗ Not done: the user said no. Do not do it, and do not reach the same result another way. Go on with the rest of the task, or answer."
    /// The end of a task that keeps coming back to what the user refused.
    static func leaves(_ request: String) -> String { HumanCheck.ask(request).french ? "D’accord, je ne le fais pas." : "OK, I won’t do it." }
    static let unanswered = "✗ Not done: this needs the user's yes, and nobody can give it here. Leave it, and say in your answer that it is left to do."
    static let otherWords = "Not done: instead of yes or no, the user said something else. Read their words first."
    static let moved =
        "✗ Not done: the user agreed, but the screen changed while they were asked. Look at the new screen; if it is still right, do it again (they are asked again)."
}

// MARK: reading the focus

extension ActionGate.Focus {
    private static let terminals = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.", "net.kovidgoyal.kitty", "org.alacritty", "com.mitchellh.ghostty",
        "com.github.wez.wezterm", "co.zeit.hyper",
    ]
    /// Return sends there, in any field that is not a search.
    private static let chats = [
        "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "org.telegram.desktop", "com.hnc.Discord",
        "com.microsoft.teams", "org.whispersystems.signal-desktop", "com.facebook.archon", "com.google.Chat", "im.beeper",
    ]
    private static let searches =
        #"\b(?:search|find|filter|spotlight|address|url|omnibox|go to|recherche[rz]?|rechercher|trouver|filtre[rz]?|adresse|chercher|buscar?|busqueda|filtrar|direccion"#
        + #"|pesquisar?|procurar|endereco|cerca|ricerca|filtra|indirizzo|suche[n]?|suchen|filtern|zoek(?:en)?|adres|szukaj|wyszukaj|sok|sog|soge)\b|検索|검색|بحث|खोज"#
    private static let messages =
        #"\b(?:messages?|chat|reply|replies|comments?|tweet|sms|write to|repondre|reponse|commentaires?|ecrire a|discussion|mensajes?|responder|comentarios?"#
        + #"|mensagem|mensagens|comentario|messaggi[oo]?|rispondi|commento|commenti|nachricht(?:en)?|antwort(?:en)?|kommentar[e]?|bericht(?:en)?|reactie|wiadomosc"#
        + #"|odpowiedz|komentarz|meddelande|svara?|melding|besked)\b|メッセージ|返信|コメント|메시지|답장|댓글|رسالة|تعليق|संदेश|टिप्पणी"#
    /// A question to an assistant is sent to nobody.
    private static let assistants = #"\b(?:chatgpt|claude|gemini|copilot|perplexity|le chat|mistral|grok|deepseek|holo|assistant|ask anything)\b"#

    private static func has(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    /// What a field is, by its role and its names. `page`: it belongs to a web page rather than to the app itself.
    static func field(role: String, subrole: String, names: [String], window: String, app: String?, page: Bool, browser: Bool) -> Kind {
        let name = ActionGate.fold(names.joined(separator: " | "))
        if let app, terminals.contains(where: app.hasPrefix) { return .terminal }
        #if os(Windows)
            // The Start menu's search and the Explorer's address bar run what is typed in them.
            if let app, app.hasPrefix("win.searchhost") || app.hasPrefix("win.startmenuexperiencehost") || app.hasPrefix("win.searchapp") { return .line }
            if app == "com.apple.finder", !has(name, #"\b(?:search|recherche[rz]?)\b"#) { return .line }
        #endif
        if role == "AXSearchField" || subrole == "AXSearchField" || browser && !page { return .search }
        if has(name, searches), !has(name, messages) { return .search }
        let assistant = has(ActionGate.fold(window) + " | " + name, assistants)
        if !assistant, LineBreak.kind(app: app, window: window, field: names) == .soft,
            has(name, messages) || app.map({ id in chats.contains(where: id.hasPrefix) }) == true
        {
            return .chat
        }
        guard role == kAXTextAreaRole else { return .line }
        // An unnamed text area in a page can be a chat: only a document or a named form is sure to take a new line.
        return LineBreak.kind(app: app, window: window, field: names) == .full ? .text : .line
    }

    /// Where the keys go now. `pid`: the app of background mode.
    static func now(pid: pid_t? = nil) -> Self {
        let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) } ?? NSWorkspace.shared.frontmostApplication
        guard let app else { return .unknown }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        guard let element = AXRead.node(root, kAXFocusedUIElementAttribute) else { return .unknown }
        AXUIElementSetMessagingTimeout(element, 0.12)
        return of(element, app: app)
    }

    static func of(_ element: AXUIElement, app: NSRunningApplication?) -> Self {
        let role = AXRead.string(element, kAXRoleAttribute), subrole = AXRead.string(element, kAXSubroleAttribute)
        guard !(role + subrole).lowercased().contains("secure") else { return Self(kind: .line, label: "password", frame: AXRead.rect(element)) }
        let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute].map { AXRead.string(element, $0) }.filter { !$0.isEmpty }
        let window = AXRead.node(element, "AXTopLevelUIElement") ?? AXRead.node(element, kAXWindowAttribute)
        var focus = Self(label: names.first ?? "", frame: AXRead.rect(element))
        let around = surroundings(of: element)
        focus.inDialog = around.dialog || window.map(isDialog) ?? false
        if let button = window.flatMap({ AXRead.node($0, kAXDefaultButtonAttribute) }) { focus.defaultButton = AXRead.string(button, kAXTitleAttribute) }
        switch role {
        case "AXButton", "AXLink", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXTab": focus.kind = .button
        case "AXTextArea", "AXTextField", "AXSearchField", "AXComboBox":
            focus.oneLine = role != kAXTextAreaRole
            focus.kind = field(
                role: role, subrole: subrole, names: names, window: window.map { AXRead.string($0, kAXTitleAttribute) } ?? "", app: app?.bundleIdentifier,
                page: around.page, browser: app.map { HiddenWindows.engine($0) != nil } ?? false)
            if focus.kind == .terminal {
                let value = AXRead.string(element, kAXValueAttribute)
                focus.line = value.suffix(4000).components(separatedBy: .newlines).last { !$0.allSatisfy(\.isWhitespace) } ?? ""
            }
        default: break
        }
        return focus
    }

    /// Whether the element belongs to a web page, and to a dialog of the page or of the app.
    static func surroundings(of element: AXUIElement) -> (page: Bool, dialog: Bool) {
        var node = element, page = false, dialog = false
        let deadline = ProcessInfo.processInfo.systemUptime + 0.15
        for _ in 0..<40 where ProcessInfo.processInfo.systemUptime < deadline {
            let role = AXRead.string(node, kAXRoleAttribute)
            if role == "AXWebArea" { page = true }
            if isDialog(node) { dialog = true }
            if role == kAXWindowRole || role == kAXSheetRole || role == kAXApplicationRole || page && dialog { break }
            guard let parent = AXRead.node(node, kAXParentAttribute) else { break }
            node = parent
        }
        return (page, dialog)
    }

    private static func isDialog(_ node: AXUIElement) -> Bool {
        AXRead.string(node, kAXRoleAttribute) == kAXSheetRole
            || ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"].contains(AXRead.string(node, kAXSubroleAttribute))
    }
}
