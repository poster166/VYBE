import Foundation
import Speech

@MainActor
final class LyricsSyncManager {
    static let shared = LyricsSyncManager()
    private var recognizer: SFSpeechRecognizer?
    private var recognitionTask: SFSpeechRecognitionTask?
    private init() {}

    func synchronize(trackID: String, audioURL: URL, lyrics: String, completion: @escaping ([String: Any]) -> Void) {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    completion(["id": trackID, "success": false, "message": "Speech recognition permission is needed. Enable it in iPhone Settings."])
                    return
                }
                self.runRecognition(trackID: trackID, audioURL: audioURL, lyrics: lyrics, completion: completion)
            }
        }
    }

    private func runRecognition(trackID: String, audioURL: URL, lyrics: String, completion: @escaping ([String: Any]) -> Void) {
        recognitionTask?.cancel()
        guard let speech = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(),
              speech.isAvailable else {
            completion(["id": trackID, "success": false, "message": "Speech recognition is unavailable right now. Your lyrics are saved."])
            return
        }
        guard speech.supportsOnDeviceRecognition else {
            completion(["id": trackID, "success": false, "message": "Offline speech recognition is not supported for the current language. Your lyrics are saved, but not synced."])
            return
        }
        recognizer = speech
        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        recognitionTask = speech.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if error != nil {
                Task { @MainActor in
                    completion(["id": trackID, "success": false, "message": "The vocals could not be recognised clearly. Your imported lyrics are saved."])
                    self.recognitionTask = nil
                }
                return
            }
            guard let result, result.isFinal else { return }
            let segments = result.bestTranscription.segments.map {
                ["text": $0.substring, "time": $0.timestamp, "duration": $0.duration] as [String: Any]
            }
            Task { @MainActor in
                let aligned = self.align(lyrics: lyrics, segments: segments)
                if aligned.isEmpty {
                    completion(["id": trackID, "success": false, "message": "No vocal timing could be matched. Your imported lyrics are still saved."])
                } else {
                    completion(["id": trackID, "success": true, "lines": aligned])
                }
                self.recognitionTask = nil
            }
        }
    }

    private func words(_ value: String) -> [String] {
        value.lowercased().components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { !$0.isEmpty }
    }

    private func editDistance(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            previous = current
        }
        return previous[b.count]
    }

    private func align(lyrics: String, segments: [[String: Any]]) -> [[String: Any]] {
        struct WordStamp { let word: String; let time: Double }
        var transcript: [WordStamp] = []
        for segment in segments {
            guard let text = segment["text"] as? String else { continue }
            let time = segment["time"] as? Double ?? 0
            let duration = segment["duration"] as? Double ?? 0
            let tokens = words(text)
            for (index, token) in tokens.enumerated() {
                transcript.append(WordStamp(word: token, time: time + (tokens.count > 1 ? duration * Double(index) / Double(tokens.count) : 0)))
            }
        }
        let lyricLines = lyrics.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !transcript.isEmpty, !lyricLines.isEmpty else { return [] }
        var cursor = 0
        var output: [[String: Any]] = []
        for line in lyricLines {
            let target = words(line)
            guard !target.isEmpty else { continue }
            let upper = min(transcript.count - 1, cursor + max(45, target.count * 7))
            var bestScore = -Double.infinity
            var bestStart = min(cursor, transcript.count - 1)
            var bestLength = min(target.count, transcript.count - bestStart)
            if cursor <= upper {
                for start in cursor...upper {
                    let minLength = max(1, target.count - 2)
                    let maxLength = min(transcript.count - start, target.count + 3)
                    if minLength > maxLength { continue }
                    for length in minLength...maxLength {
                        let candidate = transcript[start..<(start + length)].map { $0.word }
                        let distance = editDistance(target, candidate)
                        let score = 1.0 - Double(distance) / Double(max(target.count, candidate.count))
                        if score > bestScore { bestScore = score; bestStart = start; bestLength = length }
                    }
                }
            }
            output.append(["text": line, "time": transcript[bestStart].time, "confidence": max(0, bestScore)])
            cursor = min(transcript.count, bestStart + bestLength)
        }
        return output
    }
}
