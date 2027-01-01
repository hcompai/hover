import Foundation

/// Apps that open at once, by the names people and iPhones give them. The others go through the phone's search.
public enum Apps {
    public static func identifier(_ name: String) -> String? { known[key(name)] }

    private static func key(_ name: String) -> String {
        name.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter || $0.isNumber }
    }

    private static let known: [String: String] = {
        var out: [String: String] = [:]
        for (id, names) in list { for name in names.split(separator: ",") { out[key(String(name))] = id } }
        return out
    }()

    private static let list: [(String, String)] = [
        ("com.apple.Preferences", "Settings,Réglages"), ("com.apple.mobilesafari", "Safari"), ("com.apple.MobileSMS", "Messages"),
        ("com.apple.Maps", "Maps,Apple Maps,Plans"), ("com.apple.mobilecal", "Calendar,Calendrier"), ("com.apple.reminders", "Reminders,Rappels"),
        ("com.apple.mobiletimer", "Clock,Horloge"), ("com.apple.mobilenotes", "Notes"), ("com.apple.mobilemail", "Mail"),
        ("com.apple.mobileslideshow", "Photos"), ("com.apple.camera", "Camera,Appareil photo"), ("com.apple.mobilephone", "Phone,Téléphone"),
        ("com.apple.MobileAddressBook", "Contacts"), ("com.apple.facetime", "FaceTime"), ("com.apple.Music", "Music,Apple Music,Musique"),
        ("com.apple.podcasts", "Podcasts"), ("com.apple.AppStore", "App Store"), ("com.apple.weather", "Weather,Météo"),
        ("com.apple.calculator", "Calculator,Calculette,Calculatrice"), ("com.apple.DocumentsApp", "Files,Fichiers"),
        ("com.apple.shortcuts", "Shortcuts,Raccourcis"),
        ("com.apple.Health", "Health,Santé"), ("com.apple.news", "News"), ("com.apple.stocks", "Stocks,Bourse"),
        ("com.apple.VoiceMemos", "Voice Memos,Dictaphone"),
        ("com.apple.iBooks", "Books,Livres"), ("com.apple.Translate", "Translate,Traduire"), ("com.apple.tv", "TV,Apple TV"),
        ("com.apple.findmy", "Find My,Localiser"),
        ("com.apple.Home", "Home,Maison"), ("com.apple.journal", "Journal"), ("com.apple.freeform", "Freeform"), ("com.apple.compass", "Compass,Boussole"),
        ("com.google.Maps", "Google Maps"), ("com.google.Gmail", "Gmail"), ("com.google.chrome.ios", "Chrome,Google Chrome"),
        ("com.google.ios.youtube", "YouTube"),
        ("com.google.calendar", "Google Calendar,Google Agenda"), ("com.google.Drive", "Google Drive"), ("net.whatsapp.WhatsApp", "WhatsApp"),
        ("com.burbn.instagram", "Instagram"), ("com.atebits.Tweetie2", "X,Twitter"), ("com.linkedin.LinkedIn", "LinkedIn"), ("com.spotify.client", "Spotify"),
        ("com.tinyspeck.chatlyio", "Slack"), ("ph.telegra.Telegraph", "Telegram"), ("org.whispersystems.signal", "Signal"), ("com.ubercab.UberClient", "Uber"),
        ("com.ubercab.UberEats", "Uber Eats"), ("com.deliveroo.orderapp", "Deliveroo"), ("com.netflix.Netflix", "Netflix"),
        ("com.facebook.Messenger", "Messenger"),
        ("com.zhiliaoapp.musically", "TikTok"), ("notion.id", "Notion"),
    ]
}
