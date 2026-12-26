import Foundation
@testable import DiveKit

// MARK: 15 languages, and no setting between them
@MainActor func languageChecks() {
    // Telling a language from a few words.
    let requests: [(String, String?)] = [
        ("open Safari", "en"), ("Turn on dark mode", "en"), ("Click on Paramètres", "en"), ("Book a table at Chez Janou", "en"),
        ("What's the weather in Paris?", "en"), ("Ouvre Spotify et mets du jazz", "fr"), ("Quel temps fait-il à New York ?", "fr"),
        ("Clique sur Settings", "fr"), ("Va sur YouTube", "fr"), ("Archive ce mail", "fr"), ("Fasse diese Seite zusammen", "de"),
        ("Activa el modo oscuro", "es"), ("Attiva la modalità scura", "it"), ("Ative o modo escuro", "pt"), ("Zet de donkere modus aan", "nl"),
        ("Włącz tryb ciemny", "pl"), ("Slå på mörkt läge", "sv"), ("Ota tumma tila käyttöön", "fi"), ("Safariを開いて", "ja"), ("Safari 열어줘", "ko"),
        ("افتح Safari", "ar"), ("Safari खोलो", "hi"), ("ok", nil), ("Spotify", nil),
    ]
    for (text, code) in requests { check(SpokenLanguage.of(text) == code, "“\(text)” is \(code ?? "unclear"), not \(SpokenLanguage.of(text) ?? "unclear")") }

    // What each engine is asked for: nothing on automatic, the choice when there is one.
    let defaults = UserDefaults.standard
    let saved = ["spokenLanguage", "speechInputLanguage"].map { ($0, defaults.object(forKey: $0)) }
    defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
    func scribe() -> String { ScribeSession.request(auth: .key("k"), terms: []).url?.query ?? "" }
    func whisper() -> String {
        String(decoding: WhisperGPU.remoteRequest(URL(string: "http://127.0.0.1:18004/v1")!, pcm: Data(), prompt: "").httpBody ?? Data(), as: UTF8.self)
    }
    func parakeet(_ word: String) -> Bool { Parakeet.written(word, SpokenLanguage.alphabet(for: SpokenLanguage.chosen)) }
    defaults.removeObject(forKey: "spokenLanguage")
    for former in ["fr", "en", nil] {
        defaults.set(former, forKey: "speechInputLanguage")
        check(
            SpokenLanguage.chosen == nil && GradiumSession.config(delay: 10)["language"] as? String == "any" && !scribe().contains("language_code")
                && !whisper().contains("name=\"language\""), "automatic, whatever was chosen before (\(former ?? "nothing"))")
    }
    check(
        [" Space", "'s", " l’été", "cœur", "e\u{301}", " Straße", " niño", " żółć", " smörgås", " blåbær"].allSatisfy(parakeet)
            && ![" Спа", " και", " český"].contains(where: parakeet), "Parakeet writes the languages it shares with Hover, and no other")
    defaults.set("fr", forKey: "spokenLanguage")
    check(
        GradiumSession.config(delay: 10)["language"] as? String == "fr" && scribe().contains("language_code=fr")
            && whisper().contains("name=\"language\"\r\n\r\nfr\r\n") && parakeet("été") && !parakeet("ß"), "French only, when chosen")
    defaults.set("ja", forKey: "spokenLanguage")
    check(GradiumSession.config(delay: 10)["language"] as? String == "ja" && parakeet("été"), "a language Parakeet does not know leaves it as on automatic")
    let pod = WhisperGPU.remote != nil
    check(
        FinalWords.knows("ja") == pod && FinalWords.available == pod && FinalWords.ready == pod && FinalWords.knows("fr") && FinalWords.knows(nil),
        "Parakeet does not hear a language it does not know")
    defaults.set("tlh", forKey: "spokenLanguage")
    check(SpokenLanguage.chosen == nil, "an unknown language is automatic")
    defaults.removeObject(forKey: "spokenLanguage")
    check(
        SpokenLanguage.all.count == 15 && SpokenLanguage.all.filter { SpokenLanguage.onThisMac($0.code) }.count == 10,
        "15 languages with Gradium, 10 of them on this Mac")

    // Stop, at once and on this Mac.
    let stops = [
        "Stop!", "Arrête !", "arrête-toi", "Annule.", "Stopp!", "Hör auf!", "Detente", "¡Para!", "Fermati", "Basta!", "Pare", "Hou op", "Przestań",
        "Sluta", "Slutt", "Lopeta", "止めて", "ストップ", "멈춰", "그만해", "توقف", "रुको",
    ]
    for word in stops { check(LocalIntent.isStop(word), "“\(word)” stops") }
    check(
        !LocalIntent.isStop("Para", soFar: true) && LocalIntent.isStop("Arrête", soFar: true) && LocalIntent.isStop("멈춰", soFar: true),
        "“para” may begin another request, so it stops only once they have finished")
    // Hover asked "for how many?": "seis" is the answer, except from someone who chose Finnish.
    check(!LocalIntent.isStop("Seis"), "“seis” is six")
    defaults.set("fi", forKey: "spokenLanguage")
    check(LocalIntent.isStop("Seis!") && !LocalIntent.isStop("Seis", soFar: true), "“seis” stops in Finnish")
    defaults.removeObject(forKey: "spokenLanguage")
    for word in ["Cancela", "Annulla", "Annuleer", "Anuluj", "Avbryt", "Keskeytä", "إلغاء"] {
        check(LocalIntent.isStop(word) && !LocalIntent.isStop(word, soFar: true), "“\(word)” stops once they have finished: “\(word) …” may be a request")
    }
    for text in ["non", "arrête la musique", "stop clicking everywhere", "para mañana, reserva una mesa", "はい"] {
        check(!LocalIntent.isStop(text), "“\(text)” is no stop word")
    }

    for text in ["Forget everything.", "Oublie tout !", "Vergiss alles", "Olvida todo", "全部忘れて", "다 잊어줘"] {
        check(LocalIntent.forgets(text), "“\(text)” starts a new conversation")
    }
    for text in ["forget it", "New conversation", "forget everything in the cart", "oublie tout ce qui est rouge", "oublie"] {
        check(!LocalIntent.forgets(text), "“\(text)” goes to Holo")
    }

    // A sentence left open keeps the turn.
    let open = [
        "Ouvre Slack et", "Clique sur le", "envoie-lui un message genre, euh", "Öffne die Mail von", "Abre el correo de", "Apri la mail di", "Open the",
        "Safariを",
    ]
    for text in open {
        check(Ears.continues(text), "“\(text)” goes on")
    }
    let over = [
        "Ouvre Slack.", "Ferme la fenêtre", "Mach das Fenster zu", "Abre el correo de Ana", "Open the mail", "Safariを開いて。", "डार्क मोड चालू करो।",
    ]
    for text in over {
        check(!Ears.continues(text), "“\(text)” is over")
    }
    check(Ears.dropInvented("Merci.", voiced: 1).isEmpty && Ears.dropInvented("Merci d'archiver ce mail", voiced: 2) != "", "a lone “merci” is noise")
    check(
        SpokenLanguage.join(["Safari", "を", "開いて"]) == "Safari を開いて" && SpokenLanguage.join(["Ouvre", "Safari"]) == "Ouvre Safari"
            && SpokenLanguage.count("ダークモードをオンにして") >= 2 && SpokenLanguage.count("Ouvre Safari") == 2, "Japanese has no spaces")

    // French has the commands that English has without the model.
    let keys: [(String, [String])] = [
        ("gauche gauche bas", ["press left", "press left", "press down"]), ("à droite trois fois", ["press right", "press right", "press right"]),
        ("Entrée", ["press return"]), ("Ferme l'onglet", ["press cmd+w"]), ("Descends.", ["press pagedown"]), ("tout en haut", ["press cmd+up"]),
    ]
    for (text, lines) in keys { check(InstantCommand.parse(text)?.lines == lines, "“\(text)” → \(lines)") }
    for text in ["non", "coupe le son", "descends jusqu'aux commentaires", "la page", "oui"] {
        check(InstantCommand.parse(text) == nil, "“\(text)” goes to Holo")
    }
    // A pause in the middle of a sentence presses nothing.
    for text in [
        "Enter a", "Copy a", "Cut a", "Paste a", "Write a", "Enter the", "Copy to", "Coupe le", "Colle le", "Copie la", "Descends et", "Left then",
    ] {
        check(InstantCommand.parse(text) == nil, "“\(text)” is not finished")
    }
    for text in ["Copie s'il te plaît", "Paste please", "Left three times", "Zoom in", "Go back", "Colle stp"] {
        check(InstantCommand.parse(text) != nil, "“\(text)” is a command")
    }
    let openings = [
        "Ouvre Safari.", "Lance l'app Calculator", "Peux-tu ouvrir Safari ?", "Öffne Safari", "Abre Safari", "Apri Safari", "Otwórz Safari",
        "Safariを開いて", "Safari 열어줘",
    ]
    for text in openings.map(withAppsHere) {
        check(LocalIntent.match(text) != nil, "“\(text)” opens the app at once")
    }
    check(
        LocalIntent.match("Ouvre Safari et cherche la météo") == nil && LocalIntent.match("Ouvre le dernier mail de Léa") == nil,
        "more than an app goes to Holo")
    func tools(_ request: String) -> Set<String> {
        Set(HoloTools.schemas(for: request).compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
    }
    check(
        tools("Descends jusqu'en bas de la page").contains("scroll_to_end") && tools("Copie ce paragraphe").contains("copy_part")
            && tools("Ouvre les réglages") == tools("Open the settings"), "a request in French gets the tools it would get in English")
    check(tools("Kopier diesen Absatz in meine Notizen").contains("copy_part"), "a request Hover cannot read keeps the tools it may need")

    // Questions, in any script, reach the user.
    for text in ["どのカレンダーに追加しますか？", "どちらにしますか。", "أي تقويم تريد؟"] { check(ReplyPolicy.asksBack(text), "“\(text)” is a question") }
    check(
        RequestReading(traits: [.contents]).asksForWords && RequestReading(traits: [.answer]).asksForWords
            && !RequestReading(traits: [.close, .everyItem]).asksForWords, "a summary is shown, in any language")
    // An offer after a finished job is no question: the job is checked, and nothing waits for an answer.
    for text in [
        "He enviado el correo. ¿Necesitas algo más?", "Ho inviato l'email. Ti serve altro?", "Ho finito. Posso fare qualcos'altro?",
        "Enviei o e-mail. Precisa de mais alguma coisa?", "Die E-Mail ist gesendet. Brauchst du noch etwas?", "De e-mail is verstuurd. Heb je nog iets nodig?",
        "E-mail wysłany. Czy potrzebujesz czegoś jeszcze?", "Mejlet är skickat. Behöver du något mer?", "E-posten er sendt. Trenger du noe mer?",
        "Sähköposti on lähetetty. Tarvitsetko jotain muuta?", "メールを送信しました。他に何かありますか？", "이메일을 보냈습니다. 더 필요한 것이 있나요?",
        "تم إرسال البريد. هل تحتاج إلى أي شيء آخر؟", "ईमेल भेज दिया। क्या आपको और कुछ चाहिए?",
    ] { check(!ReplyPolicy.asksBack(text), "“\(text)” only offers more") }
    for text in [
        "¿La cancelo, la muevo u otra cosa?", "La fecha está puesta. ¿A qué hora quieres la mesa?", "Vuoi un altro orario?",
        "Soll ich es löschen, verschieben oder etwas anderes?", "O carrinho está pronto. Faço o pedido?", "Zwei Termine gefunden. Welchen soll ich absagen?",
    ] { check(ReplyPolicy.asksBack(text), "“\(text)” needs an answer") }

    // Where Holo is, or what it would do, is no answer in any language.
    for text in [
        "J'ai ouvert la page.", "La page est maintenant ouverte.", "He abierto la página.", "Ho aperto la pagina.", "Estou na página de definições.",
        "Ich habe die Seite geöffnet.", "Ik heb de pagina geopend.", "Otworzyłem stronę.", "Jag har öppnat sidan.", "Jeg har åpnet siden.", "Avasin sivun.",
        "ページを開きました。", "페이지를 열었습니다.", "لقد فتحت الصفحة", "मैंने पेज खोल दिया है।",
    ] { check(Agent.reportsNavigation(text), "“\(text)” only says where Holo is") }
    for text in [
        "Clique sur le bouton Envoyer.", "Je vais ouvrir les réglages.", "Haz clic en Enviar.", "Voy a abrir los ajustes.", "Fai clic su Invia.",
        "Clique em Enviar.", "Klicke auf Senden.", "Ich werde die Einstellungen öffnen.", "Klik op Verzenden.", "Kliknij Wyślij.", "Klicka på Skicka.",
        "Klikk på Send.", "Napsauta Lähetä.", "送信ボタンをクリックします。", "보내기 버튼을 클릭합니다.", "انقر على إرسال", "भेजें बटन पर क्लिक करें।",
    ] { check(Agent.describesAction(text), "“\(text)” is still to do") }
    for text in [
        "Marie demande si tu es libre jeudi.", "Ouvre les réglages du compte.", "Je suis sûr que la réunion est à 15 h.", "Il y a trois mails non lus.",
        "Abril es el mes más barato.", "La reunión es a las tres.", "Il treno parte alle nove.", "Das Treffen ist um drei.", "会議は3時です。", "회의는 세 시입니다.",
        "الاجتماع في الثالثة", "मीटिंग तीन बजे है।",
    ] { check(!Agent.reportsNavigation(text) && !Agent.describesAction(text), "“\(text)” is an answer") }

    // "Read Marie's email and archive it": the reply is shown, and the archiving is still checked.
    var read = ReplyPolicy("Read Marie's email and archive it")
    check(!read.wantsText && read.completion("Done.") == .completed, "an order at first sight")
    read.tellWords()
    check(!read.wantsText && read.completion("She asks for the budget.") == .finished("She asks for the budget."), "shown, and not taken for a mere question")
    read.follow("Open the calendar")
    check(!read.showsReply, "a new action supersedes it")
    check(!ReplyPolicy.asksBack("ダークモードをオンにしました。") && Agent.isAnswerRequest("كم عدد الرسائل غير المقروءة؟"), "a report is not")

    // Hover's own sentences follow the request.
    defer { Phrases.follow("Open the calendar") }
    Phrases.follow("Réserve une table pour ce soir")
    check(Phrases.shown(Watch.hidden).hasPrefix("Laissez un coin"), "the user is told in French to leave a corner of the window visible")
    check(Phrases.shown("Waiting for you") == "J’ai besoin de vous" && Phrases.shown("Safari 26") == "Safari 26", "French after a request in French")
    check(
        Phrases.shown(.failed("Stopped after 60 steps."), for: nil) == .failed("Stopped after 60 steps.")
            && Phrases.shown(.asks("Stopped"), for: nil) == .asks("Arrêté"), "the app reads a failure in English, to tell a stop from it")
    Phrases.follow("ok")
    check(Phrases.french, "“ok” does not change the language")
    check(
        Phrases.shown("Stopped after 60 steps.") == "Arrêté après 60 étapes."
            && Phrases.shown(Agent.unconfirmed("Le mail est parti.", stopped: false, warning: nil))
                == "Je n’ai pas pu le confirmer à l’écran. Vérifiez avant de recommencer quoi que ce soit. Je pense que le résultat est : Le mail est parti.",
        "sentences with something in them: \(Phrases.shown(Agent.unconfirmed("Le mail est parti.", stopped: false, warning: nil)))")
    check(
        [
            HumanCheck.tooLong, HumanCheck.tooMany, Agent.languageUnanswered, Agent.unconfirmed("", stopped: true, warning: nil),
            Agent.describe(URLError(.timedOut)),
        ]
        .allSatisfy { Phrases.inFrench($0) != $0 }, "every sentence of the task has its French")
    Phrases.follow("Open the calendar")
    check(Phrases.shown("Waiting for you") == "Waiting for you", "English after a request in English")

    // The voice of a reply is the one of its language.
    let british = Locale(identifier: "en-GB")
    check(
        SpokenLanguage.voice(for: "The meeting is at 3 pm.", english: british) == british
            && SpokenLanguage.voice(for: "La réunion est à 15 h.", english: british).identifier == "fr-FR", "a French answer gets a French voice")
}
