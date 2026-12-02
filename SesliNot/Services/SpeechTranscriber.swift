import Foundation
import Speech
import AVFoundation
import Observation

/// Ses motorunun kendi iş parçacığından güvenle erişilen tanıma isteği kutusu.
/// (Metotlar `nonisolated`: Xcode'un "Default Actor Isolation = MainActor" ayarında da ses iş parçacığından çağrılabilsin.)
private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var request: SFSpeechAudioBufferRecognitionRequest?

    nonisolated init() {}

    nonisolated func set(_ newValue: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        request = newValue
        lock.unlock()
    }

    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let current = request
        lock.unlock()
        current?.append(buffer)
    }
}

/// Tanıma iş parçacığından transcriber'a zayıf (weak) referans; döngüsel tutmayı önler.
private final class WeakTranscriber: @unchecked Sendable {
    weak var value: SpeechTranscriber?
    init(_ value: SpeechTranscriber) { self.value = value }
}

/// Mikrofonu dinler ve Türkçe konuşmayı canlı olarak yazıya çevirir.
@MainActor
@Observable
final class SpeechTranscriber {
    private(set) var transcript = ""
    private(set) var isRecording = false
    private(set) var isOnDevice = false
    var errorMessage: String?

    @ObservationIgnored private var committed = ""
    @ObservationIgnored private var partial = ""
    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "tr-TR"))
    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private let box = RequestBox()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var finalReceived = false
    @ObservationIgnored private var emptySegments = 0
    @ObservationIgnored private var finalWaiter: CheckedContinuation<Void, Never>?

    // MARK: - Başlat / durdur

    func start() async {
        guard !isRecording else { return }
        errorMessage = nil

        guard await Self.requestPermissions() else {
            errorMessage = "Mikrofon veya konuşma tanıma izni verilmedi. iPhone Ayarları > Sesli Not bölümünden izin verebilirsin."
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Türkçe konuşma tanıma şu an kullanılamıyor."
            return
        }

        committed = ""
        partial = ""
        transcript = ""
        emptySegments = 0

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            startSegment(with: recognizer)

            let input = audioEngine.inputNode
            input.removeTap(onBus: 0)
            Self.installTap(on: input, box: box)
            audioEngine.prepare()
            try audioEngine.start()
            isRecording = true
        } catch {
            cleanup()
            errorMessage = "Kayıt başlatılamadı: \(error.localizedDescription)"
        }
    }

    /// Kaydı durdurur ve son metni döndürür.
    func stop() async -> String {
        guard isRecording else { return transcript }
        isStopping = true
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()

        await waitForFinal(seconds: 2)

        commitPartial()
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        cleanup()
        return text
    }

    /// Kaydı kaydetmeden iptal eder.
    func cancel() {
        resumeFinalWaiter()
        cleanup()
        committed = ""
        partial = ""
        transcript = ""
    }

    // MARK: - Tanıma

    private func startSegment(with recognizer: SFSpeechRecognizer) {
        task?.cancel()

        let newRequest = SFSpeechAudioBufferRecognitionRequest()
        newRequest.shouldReportPartialResults = true
        newRequest.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            newRequest.requiresOnDeviceRecognition = true
            isOnDevice = true
        } else {
            isOnDevice = false
        }
        request = newRequest
        box.set(newRequest)

        generation += 1
        let gen = generation
        let target = WeakTranscriber(self)
        task = Self.makeTask(recognizer: recognizer, request: newRequest) { text, isFinal, error in
            Task { @MainActor in
                target.value?.handle(gen: gen, text: text, isFinal: isFinal, error: error)
            }
        }
    }

    private func handle(gen: Int, text: String?, isFinal: Bool, error: (any Error)?) {
        guard gen == generation else { return }

        if let text {
            // Kısa bir duraklamadan sonra tanıyıcı yeni bir cümleye başlayıp önceki metni
            // sonuçtan çıkarabiliyor. Bunu fark edip önceki metni kalıcı olarak sakla.
            if Self.looksLikeNewUtterance(old: partial, new: text) {
                commitPartial()
            }
            partial = text
            if !text.isEmpty { emptySegments = 0 }
            updateTranscript()
        }

        guard isFinal || error != nil else { return }

        if isStopping {
            finalReceived = true
            resumeFinalWaiter()
            return
        }
        guard isRecording else { return }

        // Bölüm kendiliğinden bitti (ör. sunucu tanımasının ~1 dk sınırı veya uzun sessizlik).
        // Metni saklayıp yeni bir bölümle dinlemeye devam et.
        let segmentWasEmpty = partial.isEmpty
        commitPartial()

        if let error, !Self.isBenign(error) {
            errorMessage = "Konuşma tanıma hatası: \(error.localizedDescription)"
            stopAfterFailure()
            return
        }

        emptySegments = segmentWasEmpty ? emptySegments + 1 : 0
        if emptySegments > 10 {   // uzun süre hiç ses yoksa (yaklaşık 1 dakika) dur
            errorMessage = "Ses algılanamadı, kayıt durduruldu."
            stopAfterFailure()
            return
        }

        if let recognizer { startSegment(with: recognizer) }
    }

    private func stopAfterFailure() {
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        let keep = transcript
        cleanup()
        transcript = keep
    }

    private func commitPartial() {
        let p = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty {
            committed = committed.isEmpty ? p : committed + " " + p
        }
        partial = ""
        updateTranscript()
    }

    private func updateTranscript() {
        transcript = [committed, partial]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func waitForFinal(seconds: Double) async {
        if finalReceived { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            finalWaiter = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.resumeFinalWaiter()
            }
        }
    }

    private func resumeFinalWaiter() {
        finalWaiter?.resume()
        finalWaiter = nil
    }

    private func cleanup() {
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        task?.cancel()
        task = nil
        request = nil
        box.set(nil)
        generation += 1
        isRecording = false
        isStopping = false
        finalReceived = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Ana iş parçacığı dışında çalışan yardımcılar
    // Bu closure'lar ses/tanıma iş parçacığında çağrılır; MainActor'a bağlı olmamaları gerekir.

    nonisolated static func requestPermissions() async -> Bool {
        let speechStatus: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speechStatus == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    nonisolated private static func installTap(on node: AVAudioInputNode, box: RequestBox) {
        let format = node.outputFormat(forBus: 0)
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            box.append(buffer)
        }
    }

    nonisolated private static func makeTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        handler: @escaping @Sendable (String?, Bool, (any Error)?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, result?.isFinal ?? false, error)
        }
    }

    /// Yeni gelen sonuç öncekinin devamı değil de yeni bir cümle mi?
    nonisolated static func looksLikeNewUtterance(old: String, new: String) -> Bool {
        let o = old.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard o.count >= 8, !n.isEmpty else { return false }
        if n.count < o.count / 2 { return true }   // metin birden çok kısaldı
        let oFirst = o.split(separator: " ").first.map { $0.lowercased() } ?? ""
        let nFirst = n.split(separator: " ").first.map { $0.lowercased() } ?? ""
        return n.count < o.count && !oFirst.hasPrefix(nFirst) && !nFirst.hasPrefix(oFirst)
    }

    /// "Konuşma algılanmadı" ve "iptal edildi" gibi önemsiz hatalar.
    nonisolated private static func isBenign(_ error: any Error) -> Bool {
        let ns = error as NSError
        if ns.domain == "kAFAssistantErrorDomain" && [203, 216, 1110].contains(ns.code) { return true }
        if ns.domain == "kLSRErrorDomain" && ns.code == 301 { return true }
        return false
    }
}
