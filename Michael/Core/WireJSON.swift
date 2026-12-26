import Foundation

/// WireJSON makes the JSON encoders and decoders for everything sent to oscar
/// or to other Zood clients.
///
/// Binary values (Data) are standard base64 with padding, which is what oscar
/// (Go's encoding/base64.StdEncoding) and george (android.util.Base64.NO_WRAP)
/// use. Encoding a NaN or infinite number fails instead of producing JSON
/// that george's parser would reject.
nonisolated enum WireJSON {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        encoder.dataEncodingStrategy = .base64
        encoder.nonConformingFloatEncodingStrategy = .throw
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dataDecodingStrategy = .base64
        return decoder
    }
}
