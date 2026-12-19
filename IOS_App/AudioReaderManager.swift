import Foundation
import AVFoundation
import SwiftUI
import Combine

/// Singleton text-to-speech reader that allows users to listen to articles.
/// Supports background audio (the app must enable the "Audio, AirPlay, and Picture in Picture"
/// background mode capability in the project) and Now Playing controls.
@MainActor
final class AudioReaderManager: NSObject, ObservableObject {
    static let shared = AudioReaderManager()

    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isPaused: Bool = false
    @Published private(set) var currentArticleId: String?
    @Published private(set) var currentTitle: String = ""
    @Published private(set) var progress: Double = 0
    @Published var rate: Float = AVSpeechUtteranceDefaultSpeechRate * 0.95

    private let synthesizer = AVSpeechSynthesizer()
    private var totalCharacters: Int = 1
    private var spokenCharacters: Int = 0
    private var currentParagraphs: [String] = []
    private var utteranceStartOffsets: [ObjectIdentifier: Int] = [:]
    private var lastUtteranceId: ObjectIdentifier?

    private let audioSessionQueue = DispatchQueue(label: "co.etherworld.audiosession", qos: .userInitiated)

    override init() {
        super.init()
        synthesizer.delegate = self
        configureAudioSession()
    }

    private func configureAudioSession(activate: Bool? = nil) {
        audioSessionQueue.async {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(
                    .playback,
                    mode: .spokenAudio,
                    options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers]
                )
                if let activate {
                    if activate {
                        try session.setActive(true)
                    } else {
                        try session.setActive(false, options: [.notifyOthersOnDeactivation])
                    }
                }
            } catch {
                print("⚠️ Audio session config failed: \(error)")
            }
        }
    }

    private func deactivateAudioSession() {
        audioSessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    private func bestEnglishVoice() -> AVSpeechSynthesisVoice? {
        let preferredLocale: String = {
            let id = Locale.current.identifier.replacingOccurrences(of: "_", with: "-").lowercased()
            let preferredLang = (Locale.preferredLanguages.first ?? "").replacingOccurrences(of: "_", with: "-").lowercased()
            let combined = preferredLang.isEmpty ? id : preferredLang
            if combined.hasPrefix("en-gb") || id.contains("-gb") { return "en-GB" }
            if combined.hasPrefix("en-in") || id.contains("-in") { return "en-IN" }
            return "en-US"
        }()

        let qualityRank: (AVSpeechSynthesisVoiceQuality) -> Int = { quality in
            switch quality {
            case .premium: return 3
            case .enhanced: return 2
            case .default: return 1
            @unknown default: return 0
            }
        }

        let allVoices = AVSpeechSynthesisVoice.speechVoices()
        let localeMatches = allVoices.filter {
            $0.language.replacingOccurrences(of: "_", with: "-").caseInsensitiveCompare(preferredLocale) == .orderedSame
        }
        if let bestForLocale = localeMatches.max(by: { qualityRank($0.quality) < qualityRank($1.quality) }) {
            return bestForLocale
        }

        let fallbackLocales = ["en-US", "en-GB", "en-IN"]
        let englishMatches = allVoices.filter { voice in
            let lang = voice.language.replacingOccurrences(of: "_", with: "-")
            return fallbackLocales.contains { $0.caseInsensitiveCompare(lang) == .orderedSame }
        }
        if let bestEnglish = englishMatches.max(by: { qualityRank($0.quality) < qualityRank($1.quality) }) {
            return bestEnglish
        }

        return AVSpeechSynthesisVoice(language: "en-US")
    }

    private func makeUtterance(for text: String, voice: AVSpeechSynthesisVoice?) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = rate
        utterance.pitchMultiplier = 1.0
        utterance.postUtteranceDelay = 0.25
        utterance.voice = voice
        return utterance
    }

    private func queueParagraphs(_ paragraphs: [(offset: Int, text: String)]) {
        utteranceStartOffsets.removeAll()
        lastUtteranceId = nil
        let voice = bestEnglishVoice()

        for (index, item) in paragraphs.enumerated() {
            let utterance = makeUtterance(for: item.text, voice: voice)
            let key = ObjectIdentifier(utterance)
            utteranceStartOffsets[key] = item.offset
            if index == paragraphs.count - 1 {
                lastUtteranceId = key
            }
            synthesizer.speak(utterance)
        }
    }

    func play(article: Article) {
        let bodySource = article.contentHTML.isEmpty ? article.excerpt : article.contentHTML
        let bodyParagraphs = Self.extractParagraphs(fromHTML: bodySource)
        let titleClean = Self.stripURLs(article.title).trimmingCharacters(in: .whitespacesAndNewlines)

        var paragraphs: [String] = []
        if !titleClean.isEmpty {
            paragraphs.append(titleClean)
        }
        paragraphs.append(contentsOf: bodyParagraphs)
        guard !paragraphs.isEmpty else { return }

        // If we are resuming the same article that was paused, just continue.
        if currentArticleId == article.id, isPaused {
            configureAudioSession()
            try? AVAudioSession.sharedInstance().setActive(true)
            synthesizer.continueSpeaking()
            isPaused = false
            isPlaying = true
            return
        }

        stop()
        currentArticleId = article.id
        currentTitle = article.title
        currentParagraphs = paragraphs
        totalCharacters = max(paragraphs.reduce(0) { $0 + $1.count }, 1)
        spokenCharacters = 0
        progress = 0
        configureAudioSession(activate: true)

        var offset = 0
        let indexed = paragraphs.map { text -> (offset: Int, text: String) in
            defer { offset += text.count }
            return (offset, text)
        }
        queueParagraphs(indexed)
        isPlaying = true
        isPaused = false
    }

    func pause() {
        guard synthesizer.isSpeaking, !synthesizer.isPaused else { return }
        synthesizer.pauseSpeaking(at: .word)
        isPaused = true
        isPlaying = false
    }

    func resume() {
        guard synthesizer.isPaused else { return }
        configureAudioSession(activate: true)
        synthesizer.continueSpeaking()
        isPaused = false
        isPlaying = true
    }

    func stop() {
        utteranceStartOffsets.removeAll()
        lastUtteranceId = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isPlaying = false
        isPaused = false
        currentArticleId = nil
        currentTitle = ""
        currentParagraphs = []
        spokenCharacters = 0
        progress = 0
        deactivateAudioSession()
    }

    func setRate(_ newRate: Float) {
        rate = max(AVSpeechUtteranceMinimumSpeechRate,
                   min(AVSpeechUtteranceMaximumSpeechRate, newRate))
        // Apply rate change on the remaining paragraphs from the current spoken offset.
        if isPlaying || isPaused, !currentParagraphs.isEmpty {
            var remainingItems: [(offset: Int, text: String)] = []
            var cursor = 0
            for paragraph in currentParagraphs {
                let end = cursor + paragraph.count
                if end > spokenCharacters {
                    if cursor < spokenCharacters {
                        let dropCount = spokenCharacters - cursor
                        let rest = String(paragraph.dropFirst(dropCount)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !rest.isEmpty {
                            remainingItems.append((spokenCharacters, rest))
                        }
                    } else {
                        remainingItems.append((cursor, paragraph))
                    }
                }
                cursor = end
            }

            utteranceStartOffsets.removeAll()
            lastUtteranceId = nil
            synthesizer.stopSpeaking(at: .immediate)

            guard !remainingItems.isEmpty else {
                isPlaying = false
                isPaused = false
                progress = 1.0
                return
            }

            configureAudioSession()
            try? AVAudioSession.sharedInstance().setActive(true)
            queueParagraphs(remainingItems)
            isPlaying = true
            isPaused = false
        }
    }

    static func stripURLs(_ text: String) -> String {
        text.replacingOccurrences(
            of: "(https?://\\S+|www\\.\\S+)",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
    }

    @MainActor
    static func extractParagraphs(fromHTML html: String) -> [String] {
        var cleanedHTML = html
        // Remove scripts, styles, and image captions before extracting text
        let blockPatterns = [
            "(?s)<script\\b[^>]*>.*?</script>",
            "(?s)<style\\b[^>]*>.*?</style>",
            "(?s)<figcaption\\b[^>]*>.*?</figcaption>",
            "(?s)<caption\\b[^>]*>.*?</caption>",
            "<img\\b[^>]*>"
        ]
        for pattern in blockPatterns {
            cleanedHTML = cleanedHTML.replacingOccurrences(
                of: pattern,
                with: " ",
                options: [.regularExpression, .caseInsensitive]
            )
        }

        // Ensure block boundaries survive HTML-to-text conversion
        cleanedHTML = cleanedHTML.replacingOccurrences(
            of: "</?(p|div|h[1-6]|li|blockquote|section|article|tr)\\b[^>]*>|<br\\s*/?>",
            with: "\n\n",
            options: [.regularExpression, .caseInsensitive]
        )

        let rawText: String
        if Thread.isMainThread,
           let data = cleanedHTML.data(using: .utf8),
           let attributed = try? NSAttributedString(
               data: data,
               options: [.documentType: NSAttributedString.DocumentType.html,
                         .characterEncoding: String.Encoding.utf8.rawValue],
               documentAttributes: nil
           ) {
            rawText = attributed.string
        } else {
            rawText = cleanedHTML
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "&nbsp;", with: " ")
        }

        return stripURLs(rawText)
            .replacingOccurrences(of: "\r\n?", with: "\n", options: .regularExpression)
            .components(separatedBy: CharacterSet.newlines)
            .map { line in
                line.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
    }

    @MainActor
    static func stripHTML(_ html: String) -> String {
        extractParagraphs(fromHTML: html).joined(separator: "\n\n")
    }
}

extension AudioReaderManager: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                        willSpeakRangeOfSpeechString characterRange: NSRange,
                                        utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let baseOffset = self.utteranceStartOffsets[key] else { return }
            self.spokenCharacters = baseOffset + characterRange.location + characterRange.length
            self.progress = min(1.0, Double(self.spokenCharacters) / Double(self.totalCharacters))
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                        didFinish utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard key == self.lastUtteranceId else { return }
            self.utteranceStartOffsets.removeAll()
            self.lastUtteranceId = nil
            self.isPlaying = false
            self.isPaused = false
            self.progress = 1.0
            self.deactivateAudioSession()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer,
                                        didCancel utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard self.utteranceStartOffsets[key] != nil else { return }
            self.isPlaying = false
        }
    }
}

// MARK: - Inline player UI used inside ArticleDetailView

struct AudioPlayerControls: View {
    @ObservedObject var manager: AudioReaderManager = .shared
    let article: Article

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 16) {
                Button {
                    if manager.currentArticleId == article.id {
                        if manager.isPlaying {
                            manager.pause()
                        } else if manager.isPaused {
                            manager.resume()
                        } else {
                            manager.play(article: article)
                        }
                    } else {
                        manager.play(article: article)
                    }
                    HapticFeedback.light()
                } label: {
                    Image(systemName: playPauseIcon)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.indigo)
                        .clipShape(Circle())
                }
                .accessibilityLabel(playPauseLabel)
                .accessibilityIdentifier("audio-play-pause-button")

                VStack(alignment: .leading, spacing: 2) {
                    Text(manager.currentArticleId == article.id && (manager.isPlaying || manager.isPaused)
                         ? "Listen mode" : "Listen to article")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Image(systemName: "headphones")
                            .font(.caption2)
                        Text(rateLabel)
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Menu {
                    Button("0.75x") { manager.setRate(AVSpeechUtteranceDefaultSpeechRate * 0.75) }
                    Button("1.0x")  { manager.setRate(AVSpeechUtteranceDefaultSpeechRate) }
                    Button("1.25x") { manager.setRate(AVSpeechUtteranceDefaultSpeechRate * 1.25) }
                    Button("1.5x")  { manager.setRate(AVSpeechUtteranceDefaultSpeechRate * 1.5) }
                } label: {
                    Image(systemName: "speedometer")
                        .padding(8)
                        .background(Color(.systemGray6))
                        .clipShape(Circle())
                }
                .accessibilityLabel("Playback speed")

                if manager.currentArticleId == article.id && (manager.isPlaying || manager.isPaused) {
                    Button {
                        manager.stop()
                    } label: {
                        Image(systemName: "stop.fill")
                            .padding(8)
                            .background(Color(.systemGray6))
                            .clipShape(Circle())
                    }
                    .accessibilityLabel("Stop listening")
                }
            }
            if manager.currentArticleId == article.id && (manager.isPlaying || manager.isPaused) {
                ProgressView(value: manager.progress)
                    .tint(.indigo)
            }
        }
        .padding(12)
        .background(Color(.systemGray6))
        .cornerRadius(12)
    }

    private var playPauseIcon: String {
        if manager.currentArticleId == article.id, manager.isPlaying { return "pause.fill" }
        return "play.fill"
    }

    private var playPauseLabel: String {
        if manager.currentArticleId == article.id, manager.isPlaying { return "Pause listening" }
        if manager.currentArticleId == article.id, manager.isPaused  { return "Resume listening" }
        return "Listen to this article"
    }

    private var rateLabel: String {
        let factor = manager.rate / AVSpeechUtteranceDefaultSpeechRate
        return String(format: "%.2gx", Double(factor))
    }
}

