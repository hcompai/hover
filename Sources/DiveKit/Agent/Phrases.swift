import Foundation

/// What Hover says during a task in words of its own, in English and French. The code keeps the English; the user reads French
/// after a request in French. Holo's replies are already in the language of the request (`ReplyPolicy.languageInstruction`), and
/// menus and settings stay in English.
@MainActor public enum Phrases {
    /// The last request whose words told a language was in French.
    public private(set) static var french = false
    private static var last: String?

    /// Follows the request being worked on. "OK" or a name keeps the language of the one before.
    static func follow(_ request: String?) {
        guard let request, request != last else { return }
        last = request
        if let language = SpokenLanguage.of(request) { french = language == "fr" }
    }

    /// A state of the task as the user reads it. A failure stays in English: the app tells a stop from a failure by its words,
    /// and translates what it shows.
    static func shown(_ phase: Agent.Phase, for request: String?) -> Agent.Phase {
        follow(request)
        switch phase {
        case .asks(let text): return .asks(shown(text))
        case .said(let text): return .said(shown(text))
        default: return phase
        }
    }

    /// `english` in the language of the user. Anything that is not one of Hover's own sentences comes back as it is.
    public static func shown(_ english: String) -> String { french ? inFrench(english) : english }

    /// Asks whether words were for Hover, in their own language: they are no request yet, so the language of the rest stays.
    public static func leftAlone(_ left: LeftAlone) -> String {
        let words = left.words.count > 90 ? left.words.prefix(90).trimmingCharacters(in: .whitespaces) + "…" : left.words
        return switch (left.reason, inFrench(left)) {
        case (.unchecked, true): "Je n’ai pas pu vérifier que c’était pour moi : « \(words) ». Dites « oui » ou cliquez ici, et je le fais."
        case (.unchecked, false): "I couldn’t check that this was for me: “\(words)”. Say “yes” or click here, and I’ll do it."
        case (_, true): "C’est à moi que vous parlez ? Dites « oui » ou cliquez ici, et je le fais : « \(words) »"
        case (_, false): "Are you talking to me? Say “yes” or click here, and I’ll do it: “\(words)”"
        }
    }

    /// The same in the orb, in a few words: why nothing happens.
    public static func notice(_ left: LeftAlone) -> (text: String, hint: String?) {
        let french = inFrench(left)
        let again = left.again ? french ? "redites-le" : "say it again" : nil
        return switch left.reason {
        case .elsewhere: (french ? "Pas pour moi, je crois" : "Not for me, I think", nil)
        case .order: (french ? "Pas sûr que c’était pour moi" : "Not sure that was for me", french ? "dites « Hover, oui »" : "say “Hover, yes”")
        case .unsure where left.asks: (french ? "C’est pour moi ?" : "Talking to me?", french ? "dites « oui »" : "say “yes”")
        case .unsure: (french ? "Pas sûr que c’était pour moi" : "Not sure that was for me", again)
        case .unchecked: (french ? "Pas pu vérifier que c’était pour moi" : "Couldn’t check that was for me", again)
        }
    }

    private static func inFrench(_ left: LeftAlone) -> Bool { SpokenLanguage.of(left.words).map { $0 == "fr" } ?? french }

    nonisolated static func inFrench(_ english: String) -> String {
        let english = localWords(english)
        if let exact = sentences[english] { return exact }
        if let notes = english.range(of: Notebook.partial) {
            return inFrench(String(english[..<notes.lowerBound])) + " Voici ce que j’avais trouvé :\n" + english[notes.upperBound...]
        }
        for (pattern, french) in forms {
            guard let range = english.range(of: pattern, options: .regularExpression), range == english.startIndex..<english.endIndex else { continue }
            let out = english.replacingOccurrences(of: pattern, with: french, options: .regularExpression)
            // "… I think this is the result: X": what comes before is one of the sentences above.
            guard let mark = out.range(of: " Je pense que le résultat est : ") else { return out }
            return inFrench(String(out[..<mark.lowerBound])) + out[mark.lowerBound...]
        }
        return english
    }

    private nonisolated static let sentences = Dictionary(written.map { (localWords($0.key), localWords($0.value)) }, uniquingKeysWith: { a, _ in a })
    private nonisolated static let written: [String: String] = [
        "Watching": "Je surveille", Watch.hidden: "Laissez un coin de la fenêtre visible, pour que je puisse la surveiller",
        "Reacting": "Je réagis à ce qui bouge",
        "Working": "Je m’en occupe", "Waiting for you": "J’ai besoin de vous", "Hearing you…": "Je vous écoute…", "talk to steer": "parlez pour me guider",
        "paused": "en pause", "Cancel": "Annuler", "Now": "Maintenant", "Paste": "Coller", "Run once": "Exécuter une fois",
        "Read this address?": "Lire cette adresse ?", "Allow": "Autoriser", "Keep this tool?": "Garder cet outil ?", "Keep": "Garder",
        "Paste a secret?": "Coller un secret ?", "Review background action": "Vérifier l’action en arrière-plan", "Reply to Hover": "Répondre à Hover",
        Agent.forgotten: "D’accord, j’ai oublié notre conversation. Que faut-il faire ?",
        "Stopped": "Arrêté", "Paused": "En pause", "Hit a snag": "Ça a coincé", "Couldn't finish": "Je n’ai pas pu finir",
        "Thinking…": "Je réfléchis…", "Thinking harder…": "Je réfléchis encore…", "Warming up…": "Je me prépare…", "Getting ready…": "Je me prépare…",
        "You pressed Esc twice.": "Vous avez appuyé deux fois sur Échap.", "You pressed ⌘⇧.": "Vous avez appuyé sur ⌘⇧.",
        "Stopped from the Dock.": "Arrêté depuis le Dock.",
        "Stopped from the menu.": "Arrêté depuis le menu.",
        "You pressed Stop.": "Vous avez appuyé sur Stop.", "Stop the task": "Arrêter la tâche", "You said stop.": "Vous avez dit stop.",
        "You took the mouse or the keyboard.": "Vous avez repris la souris ou le clavier.",
        "I could not see the screen (Screen Recording may be off for Hover).":
            "Je n’ai pas pu voir l’écran (l’enregistrement de l’écran est peut-être désactivé pour Hover).",
        "The Mac is locked, so I stopped. Unlock it and ask again.": "Le Mac est verrouillé, je me suis arrêté. Déverrouillez-le et redemandez.",
        "Screen capture unavailable.": "La capture de l’écran n’est pas disponible.",
        "I kept scrolling through the same views without making progress.": "Je faisais défiler les mêmes pages sans avancer.",
        "I was going round in circles: the same action kept doing nothing on screen.": "Je tournais en rond : la même action ne changeait rien à l’écran.",
        "Holo lost the thread and kept talking instead of acting. Try asking again in other words.":
            "Holo a perdu le fil et parlait au lieu d’agir. Redemandez avec d’autres mots.",
        "I couldn't verify the result on screen. Check the current state before repeating the action.":
            "Je n’ai pas pu vérifier le résultat à l’écran. Vérifiez où ça en est avant de recommencer.",
        "I couldn't confirm this on screen. Check it before repeating anything.":
            "Je n’ai pas pu le confirmer à l’écran. Vérifiez avant de recommencer quoi que ce soit.",
        "The screen kept changing while I checked the conditions for that action, so I did not do it.":
            "L’écran changeait sans cesse pendant que je vérifiais les conditions de cette action : je ne l’ai pas faite.",
        "I couldn't verify the conditions for that action, so I did not do it.":
            "Je n’ai pas pu vérifier les conditions de cette action : je ne l’ai pas faite.",
        "I waited ten minutes for the human check on this page. Ask me again once you have passed it.":
            "J’ai attendu dix minutes la vérification humaine de cette page. Redemandez-moi quand vous l’aurez passée.",
        "This site keeps asking for a human check. Do this part yourself, then ask me again.":
            "Ce site redemande sans cesse une vérification humaine. Faites cette partie vous-même, puis redemandez-moi.",
        "The background app showed no change after repeated attempts. Check its window before retrying.":
            "L’app en arrière-plan n’a pas changé après plusieurs essais. Regardez sa fenêtre avant de réessayer.",
        "The background app is unavailable or unsupported. Choose a supported app with a visible window.":
            "L’app en arrière-plan n’est pas disponible ou pas prise en charge. Choisissez-en une autre, avec une fenêtre visible.",
        "The background task was interrupted. Check the chosen window.":
            "La tâche en arrière-plan a été interrompue. Regardez la fenêtre choisie.",
        "Your speech to text service did not answer. Check its connection in the Vault, or download the voice model there to use this Mac instead.":
            "Votre service de transcription n’a pas répondu. Vérifiez sa connexion dans le Vault, ou téléchargez-y le modèle vocal pour utiliser ce Mac.",
        "Your speech to text service did not answer, and the voice model on this Mac does not know the language you chose. Check the connection of the service in the Vault.":
            "Votre service de transcription n’a pas répondu, et le modèle vocal de ce Mac ne connaît pas la langue choisie. Vérifiez la connexion du service dans le Vault.",
        "Holo is busy (requests-per-minute limit). Try again in a moment.": "Holo est occupé (limite de requêtes par minute). Réessayez dans un instant.",
        "Holo is busy (rate limit). Try again in a moment.": "Holo est occupé (limite de requêtes). Réessayez dans un instant.",
        "The H API key was refused.": "La clé d’API de H a été refusée.",
        "This H account doesn’t have access to H Models.": "Ce compte H n’a pas accès à H Models.",
        "H’s server is unavailable right now. Try again in a moment.": "Le serveur de H n’est pas disponible. Réessayez dans un instant.",
        "H’s server took too long to answer. Try again in a moment.":
            "Le serveur de H a mis trop de temps à répondre. Réessayez dans un instant.",
        Agent.slowModel: "Le serveur de H est lent à répondre…", Agent.busyModel: "Holo est très demandé, je réessaie…",
        "Can’t reach H’s server. Check your connection and try again.": "Le serveur de H est injoignable. Vérifiez votre connexion et réessayez.",
        "Open the Vault and sign in with H to continue.": "Ouvrez le Vault et connectez-vous avec H pour continuer.",
        "Accessibility is off for Hover. Turn it on in System Settings › Privacy & Security › Accessibility.":
            "L’accessibilité est désactivée pour Hover. Activez-la dans Réglages Système › Confidentialité et sécurité › Accessibilité.",
        "Screen Recording is off for Hover. Turn it on in System Settings › Privacy & Security › Screen & System Audio Recording, then reopen Hover.":
            "L’enregistrement de l’écran est désactivé pour Hover. Activez-le dans Réglages Système › Confidentialité et sécurité › "
            + "Enregistrement de l’écran et de l’audio du système, puis rouvrez Hover.",
    ]

    /// Sentences with something in them: the whole text must match.
    private nonisolated static let forms: [(String, String)] = [
        (#"Stopped after (\d+) steps\."#, "Arrêté après $1 étapes."),
        (#"I was going round in circles \(([\s\S]+)\)\. Tell me another way to do it\."#, "Je tournais en rond ($1). Dites-moi comment faire autrement."),
        (
            #"I clicked “([\s\S]+)” and nothing happened\. Its controls may be hidden\."#,
            "J’ai cliqué sur « $1 » et rien ne s’est passé. Ses boutons sont peut-être cachés."
        ),
        (
            #"I kept going back to “([\s\S]+)” without getting anywhere\. Tell me what it should be\."#,
            "Je revenais sans cesse à « $1 » sans avancer. Dites-moi ce qu’il faut y mettre."
        ),
        (
            #"The background app ignored (\d+) of my clicks\. Bring it to the front, or tell me another way to do it\."#,
            "L’app en arrière-plan a ignoré $1 de mes clics. Mettez-la au premier plan, ou dites-moi comment faire autrement."
        ),
        (
            #"I'm not sure that my last action went through\. Check it before you ask me to do it again\."#,
            "Je ne suis pas sûr que ma dernière action soit passée. Vérifiez avant de me la redemander."
        ),
        (
            #"I'm not sure that my action on “([^”]+)” went through\. Check it before you ask me to do it again\."#,
            "Je ne suis pas sûr que mon action sur « $1 » soit passée. Vérifiez avant de me la redemander."
        ),
        (#"((?:I couldn't confirm|I'm not sure)[\s\S]+?) I think this is the result: ([\s\S]+)"#, "$1 Je pense que le résultat est : $2"),
        (#"The background task in (.+) failed: ([\s\S]+)"#, "La tâche en arrière-plan dans $1 a échoué : $2"),
        (#"(.+) is open\."#, "$1 est ouvert."),
    ]
}
