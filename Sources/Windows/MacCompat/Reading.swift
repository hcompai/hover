import CHoverWin
import Foundation
#if os(Windows)
    import WinSDK
#endif

#if os(Linux)
    private typealias Wide = WideText

    /// As Windows' own, for the scalars of image.h: freed with `free`.
    private func _wcsdup(_ text: UnsafePointer<wchar_t>) -> UnsafeMutablePointer<wchar_t>? {
        var count = 1
        while text[count - 1] != 0 { count += 1 }
        let copy = malloc(count * MemoryLayout<wchar_t>.size)?.assumingMemoryBound(to: wchar_t.self)
        copy?.update(from: text, count: count)
        return copy
    }
#else
    private typealias Wide = UTF16
#endif

// Vision's text recognition over the OCR that comes with Windows, and NaturalLanguage's guess of a language.

public final class VNRecognizedText: Sendable {
    public let string: String
    public let confidence: Float = 1
    init(_ string: String) { self.string = string }
}
public final class VNRecognizedTextObservation: Sendable {
    /// From 0 to 1, from the bottom left.
    public let boundingBox: CGRect
    private let text: VNRecognizedText
    init(_ text: String, _ box: CGRect) { (self.text, boundingBox) = (VNRecognizedText(text), box) }
    public func topCandidates(_ count: Int) -> [VNRecognizedText] { count > 0 ? [text] : [] }
}
public enum VNRequestTextRecognitionLevel: Sendable { case accurate, fast }

public final class VNRecognizeTextRequest {
    public var recognitionLevel = VNRequestTextRecognitionLevel.accurate, usesLanguageCorrection = true, minimumTextHeight: Float = 0
    public var recognitionLanguages: [String] = [], automaticallyDetectsLanguage = false
    public internal(set) var results: [VNRecognizedTextObservation]?
    public init() {}
}

public struct VNError: Error {}

public final class VNImageRequestHandler {
    private let image: CGImage
    public init(cgImage: CGImage) { image = cgImage }

    public func perform(_ requests: [VNRecognizeTextRequest]) throws {
        let whole = image.copied()
        for request in requests {
            var words: UnsafeMutablePointer<HVWord>?
            let tags = request.recognitionLanguages.map { $0.withCString(encodedAs: Wide.self) { _wcsdup($0) } }
            defer { for t in tags { free(t) } }
            var list = tags.map { UnsafePointer($0) } + [nil]
            let count = hv_ocr(whole.base, Int32(whole.width), Int32(whole.height), &list, &words)
            guard count >= 0 else { throw VNError() }
            defer { hv_image_free(words) }
            request.results = Self.lines((0..<Int(count)).map { words![$0] }, CGSize(width: whole.width, height: whole.height))
        }
    }

    private struct Word { let text: String, box: CGRect }
    private static func lines(_ words: [HVWord], _ size: CGSize) -> [VNRecognizedTextObservation] {
        var out: [VNRecognizedTextObservation] = [], line: [Word] = [], number: Int32 = -1
        func close() {
            guard let first = line.first else { return }
            var text = first.text
            for (a, b) in zip(line, line.dropFirst()) { text += (glued(a.text.last, b.text.first) ? "" : " ") + b.text }
            let box = line.dropFirst().reduce(first.box) { $0.union($1.box) }
            out.append(
                .init(
                    text,
                    CGRect(
                        x: box.minX / size.width, y: 1 - box.maxY / size.height, width: box.width / size.width, height: box.height / size.height)))
            line = []
        }
        for w in words {
            #if os(Linux)
                let text = withUnsafeBytes(of: w.text) { String(decodingCString: $0.bindMemory(to: wchar_t.self).baseAddress!, as: Wide.self) }
            #else
                let text = withUnsafeBytes(of: w.text) { String(decodingCString: $0.bindMemory(to: UInt16.self).baseAddress!, as: UTF16.self) }
            #endif
            let word = Word(text: text, box: CGRect(x: CGFloat(w.x), y: CGFloat(w.y), width: CGFloat(w.width), height: CGFloat(w.height)))
            // Windows makes one line of two buttons side by side, or of the cells of a table.
            if w.line != number || line.last.map({ word.box.minX - $0.box.maxX > 1.1 * max($0.box.height, word.box.height) }) == true { close() }
            number = w.line
            line.append(word)
        }
        close()
        return out
    }
    /// Chinese and Japanese are written without spaces, and come one sign at a time.
    private static func glued(_ a: Character?, _ b: Character?) -> Bool {
        func sign(_ c: Character?) -> Bool {
            c?.unicodeScalars.first.map { (0x3000...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) }
                ?? false
        }
        return sign(a) && sign(b)
    }
}

// MARK: languages

public struct NLLanguage: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public static let english = Self("en"), french = Self("fr"), german = Self("de"), spanish = Self("es"), italian = Self("it"), portuguese = Self("pt")
    public static let dutch = Self("nl"), polish = Self("pl"), swedish = Self("sv"), norwegian = Self("nb"), danish = Self("da"), finnish = Self("fi")
    public static let japanese = Self("ja"), korean = Self("ko"), arabic = Self("ar"), hindi = Self("hi")
}

/// Tells a language by its script, its commonest words and its letters: enough for the choice between a few that the shared code asks.
public final class NLLanguageRecognizer {
    public var languageConstraints: [NLLanguage] = []
    private var text = ""
    public init() {}
    public func processString(_ string: String) { text += " " + string }
    public func reset() { text = "" }
    public var dominantLanguage: NLLanguage? { languageHypotheses(withMaximum: 1).first?.key }

    public func languageHypotheses(withMaximum most: Int) -> [NLLanguage: Double] {
        let all = Self.scores(text)
        let kept = languageConstraints.isEmpty ? all : all.filter { languageConstraints.contains($0.key) }
        guard let top = kept.values.max(), top > 0 else { return [:] }
        // The share each would get if every hint counted three times as much as none.
        let powers = kept.mapValues { exp(min(12, $0 * 1.1)) }, sum = powers.values.reduce(0, +)
        return Dictionary(uniqueKeysWithValues: powers.sorted { $0.value > $1.value }.prefix(most).map { ($0.key, $0.value / sum) })
    }

    private static let words: [NLLanguage: Set<String>] = [
        .english:
            "the a an and or of to in on for with is are was be do does did this that it you your i my me we he she they what which who how when where why can could would should will not no yes please from at by as have has place send order open find show make write delete buy confirm email message want page file search go let there here now one",
        .french:
            "le la les un une des et ou de du dans sur pour avec est sont était être ce cette ces il elle je tu vous nous mon ma mes ton ta votre notre qui que quoi quel quelle comment quand où pourquoi peux peut veux veut ne pas non oui par au aux se son sa ses leur en plus fait faire ouvre envoie écris trouve commande passer passe message mets moi c'est d'un l'ordre supprimer envoyer confirmer acheter",
        .german:
            "der die das ein eine einen einem und oder von zu im in auf für mit ist sind war sein nicht kein ja nein bitte ich du sie wir er es mein dein ihr was welche wer wie wann wo warum kann soll wird werden dass den dem des auch noch nach bei aus um hat haben diese dieser dieses öffne sende schreibe bestellung senden löschen kaufen",
        .spanish:
            "el la los las un una unos y o de del en por para con es son era ser no sí si este esta estos yo tú usted mi tu su nosotros que qué cuál quién cómo cuándo dónde puedo puede quiero al se lo le les más pero hacer haz abre envía escribe busca pedido enviar mensaje hay está correo comprar borrar",
        .italian:
            "il lo la i gli le un uno una e o di del della dei in su per con è sono era essere non sì si questo questa questi io tu lei mio tuo suo noi che chi come quando dove perché posso può vuoi voglio al alla nel più ma fare apri invia scrivi cerca ordine inviare messaggio questo ho hai ha",
        .portuguese:
            "o a os as um uma e ou de do da dos das em no na por para com é são era ser não sim este esta isso eu tu você meu minha seu sua nós que quem como quando onde pode posso quero ao à se mais mas fazer abre envia escreve procura pedido enviar mensagem está têm foi",
        .dutch:
            "de het een en of van naar in op voor met is zijn was niet geen ja nee dit dat deze ik jij je u wij we hij zij mijn jouw uw wat welke wie hoe wanneer waar waarom kan wil zal moet te aan bij uit om er ook nog maar open stuur schrijf zoek bestelling verzenden plaatsen bericht",
        .polish:
            "i lub w we na do z ze od dla jest są był być nie tak to ten ta te ja ty pan pani my mój twój co który kto jak kiedy gdzie dlaczego czy może chcę się po przez o za ale już tylko otwórz wyślij napisz znajdź zamówienie złożyć wysłać wiadomość",
        .swedish:
            "en ett och eller av till i på för med är var vara inte ingen ja nej det den detta denna jag du ni vi han hon min din vad vilken vem hur när var varför kan vill ska att som om från öppna skicka skriv hitta beställning meddelande lägga har de sig så",
        .norwegian:
            "en et og eller av til i på for med er var være ikke ingen ja nei det den dette denne jeg du dere vi han hun min din hva hvilken hvem hvordan når hvor hvorfor kan vil skal at som om fra åpne send skriv finn bestilling bestillingen melding legge har de seg så",
        .danish:
            "en et og eller af til i på for med er var være ikke ingen ja nej det den dette denne jeg du i vi han hun min din hvad hvilken hvem hvordan hvornår hvor hvorfor kan vil skal at som om fra åbn send skriv find ordre ordren besked afgive har de sig så bestilling",
        .finnish:
            "ja tai on ovat oli olla ei kyllä se tämä nämä minä sinä te me hän mikä mitä kuka miten milloin missä miksi voi voinko haluan että kun jos niin mutta myös avaa lähetä kirjoita etsi tilaus viesti minun sinun tehdä",
    ].mapValues { Set($0.split(separator: " ").map(String.init)) }

    /// What people say to a computer: the short requests that hold none of the words above.
    private static let requests: [NLLanguage: Set<String>] = [
        .english:
            "turn set play stop next previous page tab window click press copy paste close dark mode volume up down scroll light save delete new file settings total",
        .french:
            "allume éteins mets mettre joue lance arrête suivant suivante précédent onglet fenêtre clique appuie copie colle ferme mode sombre volume monte descends baisse défile enregistre supprime nouveau nouvelle fichier réglages paragraphe active désactive coche téléphone",
        .german:
            "schalte schalt mach mache spiele starte stopp nächste nächster vorherige seite fenster klicke drücke kopiere kopier füge schließe schließ dunkelmodus dunklen lautstärke lauter leiser scrolle speichere lösche neue neuen datei einstellungen absatz meine meinen meiner diesen dieser diese aktiviere geh gehe",
        .spanish:
            "activa desactiva pon ponme reproduce para siguiente anterior página pestaña ventana clic pulsa copia pega cierra modo oscuro volumen sube baja guarda borra elimina nuevo nueva archivo ajustes párrafo compra",
        .italian:
            "attiva disattiva metti riproduci ferma prossima prossimo successiva precedente pagina scheda finestra clicca premi copia incolla chiudi modalità scura scuro volume alza abbassa scorri salva elimina nuovo nuova file impostazioni paragrafo effettuo totale procedi grazie pure l'ordine",
        .portuguese:
            "ative ativa desative coloque coloca toque reproduz pare próxima próximo anterior página aba separador janela clique carregue copie copia cole feche fecha modo escuro volume aumente aumenta diminua desça role salve guarde apague novo nova arquivo ficheiro configurações definições parágrafo faço",
        .dutch:
            "zet speel start stop volgende vorige pagina tabblad venster klik druk kopieer plak sluit donkere modus volume harder zachter scrol bewaar verwijder nieuw nieuwe bestand instellingen alinea",
        .polish:
            "włącz wyłącz ustaw odtwórz zatrzymaj następna następny poprzednia strona karta okno kliknij naciśnij skopiuj wklej zamknij tryb ciemny głośność przewiń zapisz usuń nowy plik ustawienia akapit",
        .swedish:
            "slå sätt spela starta stoppa nästa föregående sida flik fönster klicka tryck kopiera klistra stäng mörkt läge volymen höj sänk rulla spara ny fil inställningar stycket",
        .norwegian:
            "slå sett spill start stopp neste forrige side fane vindu klikk trykk kopier lim lukk mørk modus volumet opp ned rull lagre ny fil innstillinger avsnittet",
        .danish:
            "slå sæt afspil start stop næste forrige side fane vindue klik tryk kopier indsæt luk mørk tilstand lydstyrken op ned rul gem ny fil indstillinger afsnittet",
        .finnish:
            "ota käyttöön pois laita aseta soita käynnistä pysäytä seuraava edellinen sivu välilehti ikkuna napsauta paina kopioi liitä sulje tumma tila äänenvoimakkuus nosta laske vieritä tallenna poista uusi tiedosto asetukset",
    ].mapValues { Set($0.split(separator: " ").map(String.init)) }

    /// Letters that few others have.
    private static let letters: [(NLLanguage, String, Double)] = [
        (.french, "çêèùûœëï", 1), (.french, "éàâîô", 0.4), (.german, "ß", 2), (.german, "üöä", 0.5), (.spanish, "ñ¿¡", 2), (.spanish, "áíóú", 0.4),
        (.italian, "ìò", 1.2), (.italian, "àèù", 0.3), (.portuguese, "ãõ", 2), (.portuguese, "çâêôáéíóú", 0.4), (.polish, "ąęłńśźż", 2), (.polish, "ćó", 0.5),
        (.swedish, "ä", 0.4), (.swedish, "åö", 0.6), (.norwegian, "æø", 1), (.norwegian, "å", 0.5), (.danish, "æø", 1), (.danish, "å", 0.5),
        (.finnish, "äö", 0.6),
        (.dutch, "ĳ", 2),
    ]

    private static func scores(_ text: String) -> [NLLanguage: Double] {
        let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
        var out: [NLLanguage: Double] = [:], latin = 0, other: [NLLanguage: Int] = [:]
        for s in lower.unicodeScalars {
            switch s.value {
            case 0x3040...0x30FF: other[.japanese, default: 0] += 3
            case 0x4E00...0x9FFF: other[.japanese, default: 0] += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF: other[.korean, default: 0] += 2
            case 0x0600...0x06FF: other[.arabic, default: 0] += 1
            case 0x0900...0x097F: other[.hindi, default: 0] += 1
            case 0x61...0x7A, 0xDF...0x24F: latin += 1
            default: break
            }
        }
        if let (language, count) = other.max(by: { $0.value < $1.value }), count * 3 >= latin { return [language: 12] }
        let all = lower.components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'")).inverted).filter { !$0.isEmpty }
        guard !all.isEmpty else { return [:] }
        for (language, known) in words {
            var n = 0.0
            for w in all {
                if known.contains(w) || requests[language]?.contains(w) == true {
                    n += 1
                } else if language == .french, let cut = w.firstIndex(of: "'"), w.distance(from: w.startIndex, to: cut) <= 2 {
                    n += 1
                }
            }
            out[language] = n
        }
        for (language, set, weight) in letters { out[language, default: 0] += weight * Double(min(3, lower.filter(set.contains).count)) }
        // Endings, when no known word tells.
        let endings: [(NLLanguage, [String])] = [
            (.english, ["ing", "tion", "ed", "ly", "'s"]), (.french, ["eau", "eux", "ment", "ez", "tion", "aire"]), (.german, ["ung", "lich", "keit", "en"]),
            (.spanish, ["ción", "ado", "mente", "ar"]), (.italian, ["zione", "are", "mente", "ato"]), (.portuguese, ["ção", "ado", "mente"]),
            (.dutch, ["ing", "lijk", "en", "aan"]), (.polish, ["ać", "nie", "ego", "ów"]), (.swedish, ["ning", "ar", "or"]),
            (.finnish, ["ssa", "lla", "nen", "ään"]),
        ]
        for (language, ends) in endings {
            out[language, default: 0] += 0.25 * Double(all.filter { w in w.count > 4 && ends.contains(where: w.hasSuffix) }.count)
        }
        // What Windows itself thinks, when there is more than a name to go by.
        if all.count > 1 {
            let guesses = windows(text)
            for language in guesses { out[language, default: 0] += 1.2 / Double(guesses.count) }
        }
        return out.filter { $0.value > 0 }
    }

    private static func windows(_ text: String) -> [NLLanguage] {
        guard let raw = hv_languages(Array(text.utf16) + [0]) else { return [] }
        defer { hv_free(raw) }
        return String(decodingCString: raw, as: UTF16.self).split(separator: "\n").map { tag in
            let code = tag.prefix { $0 != "-" }.lowercased()
            return NLLanguage(["no", "nn"].contains(code) ? "nb" : code)
        }.filter { words.keys.contains($0) }
    }
}
