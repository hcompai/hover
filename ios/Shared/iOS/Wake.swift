import Foundation

/// The microphone hears the whole room: only what starts with Hover's name is for Hover.
public enum Wake {
    /// "Hover" as speech recognition writes it, in English and in French.
    private static let name =
        #"^\W*(?:(?:hey|hé|eh|ok|okay|dis|salut|bonjour)\W+)?(?:hover|hovers|hoover|over|overt|auver|auvers|hoveur|oveur|aubert|homer)\b[\s,.:;!?…-]*"#

    /// What follows the name, or nil when the words are not for Hover. Empty: the name alone.
    public static func request(_ words: String) -> String? {
        guard let hit = words.range(of: name, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(words[hit.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let stops: Set<String> = [
        "stop", "stop it", "stop that", "arrête", "arrete", "arrête toi", "arrête ça", "arrêtez", "stoppe", "annule", "cancel",
    ]
    public static func stops(_ words: String) -> Bool {
        let line = (request(words) ?? words).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return stops.contains(line.joined(separator: " "))
    }
}
