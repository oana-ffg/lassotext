import CoreGraphics
import CoreText
import Foundation
import Vision

public enum RecognitionError: LocalizedError {
    case unsupportedLanguage(String)
    case noText
    case preparationFailed

    public var errorDescription: String? {
        switch self {
        case .unsupportedLanguage(let language):
            "This Mac’s OCR engine does not support \(language). Choose Automatic or another language."
        case .noText:
            "No text found. Try a larger selection or clearer text. Your clipboard has not changed."
        case .preparationFailed:
            "LassoText could not prepare text recognition. Please quit and reopen LassoText."
        }
    }
}

/// Vision requests run off the UI actor. Captures stay in memory and are never uploaded.
public actor TextRecognizer {
    public init() {}

    public static func supportedLanguages() throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return try request.supportedRecognitionLanguages()
    }

    /// Loads Vision's models before the first capture needs them. After each macOS update,
    /// macOS compiles them again for every app, which can take most of a minute.
    public func prepare(language: String? = nil) throws {
        _ = try recognizeLines(in: Self.sampleImage(), language: language)
    }

    public func recognize(_ image: CGImage, language: String? = nil, keepLineBreaks: Bool = true) throws -> String {
        let text = try recognizeLines(in: image, language: language)
            .joined(separator: keepLineBreaks ? "\n" : " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw RecognitionError.noText }
        return text
    }

    private func recognizeLines(in image: CGImage, language: String?) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let supported = try request.supportedRecognitionLanguages()
        if let language {
            guard supported.contains(language) else { throw RecognitionError.unsupportedLanguage(language) }
            request.recognitionLanguages = [language]
            request.automaticallyDetectsLanguage = false
        } else {
            let preferred = ["en-US", "ro-RO", "da-DK"]
            request.recognitionLanguages = preferred.filter(supported.contains)
                + supported.filter { !preferred.contains($0) }
            request.automaticallyDetectsLanguage = true
        }
        try VNImageRequestHandler(cgImage: image).perform([request])
        // Preserve Vision’s reading order rather than sorting columns into each other.
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    /// Vision loads its recognition models only once it has detected text, so a blank image is not enough.
    private static func sampleImage() throws -> CGImage {
        let width = 600, height = 120
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw RecognitionError.preparationFailed }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let text = NSAttributedString(string: "Preparing text recognition", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 40, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
        context.textPosition = CGPoint(x: 30, y: 45)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        guard let image = context.makeImage() else { throw RecognitionError.preparationFailed }
        return image
    }
}
