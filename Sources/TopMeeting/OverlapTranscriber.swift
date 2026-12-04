import AVFoundation
import Foundation
import Speech

enum OverlapTranscriber {
    /// Reuse the installed speech asset. Reviewing a recording never initiates a download.
    @available(macOS 26, *)
    static func words(in file: URL, locale: Locale, terms: [String] = []) async throws -> [SpeechWord] {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo:locale) else {
            throw Gateway.error("本机未安装该语言的转写模型。")
        }
        let transcriber = SpeechTranscriber(locale:locale,transcriptionOptions:[],reportingOptions:[],
                                           attributeOptions:[.audioTimeRange,.transcriptionConfidence])
        let analyzer = SpeechAnalyzer(modules:[transcriber])
        if !terms.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = terms
            try await analyzer.setContext(context)
        }
        let input = try AVAudioFile(forReading:file)
        let reader = Task {
            var words: [SpeechWord] = []
            for try await result in transcriber.results where result.isFinal {
                let indexed = result.text.runs.compactMap { run -> SpeechWord? in
                    guard let r = run.audioTimeRange else { return nil }
                    return SpeechWord(text:String(result.text[run.range].characters),start:r.start.seconds,end:CMTimeRangeGetEnd(r).seconds,confidence:run.transcriptionConfidence)
                }
                words.append(contentsOf:indexed)
            }
            return words
        }
        return try await withTaskCancellationHandler {
            do {
                try await analyzer.start(inputAudioFile:input,finishAfterFile:true)
                return try await reader.value
            } catch {
                await analyzer.cancelAndFinishNow()
                reader.cancel()
                throw error
            }
        } onCancel: {
            reader.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
