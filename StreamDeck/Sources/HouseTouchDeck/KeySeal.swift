import CryptoKit
import Foundation
import IndigoHomeCore

/// The panel hands the API key over through the Stream Deck app. It is sealed for this run of the plugin first, so the
/// key itself is never in the Stream Deck app's messages.
struct KeySeal {
    private let own = P256.KeyAgreement.PrivateKey()
    private static let purpose = Data("House Touch API key".utf8)

    var publicKey: String { own.publicKey.x963Representation.base64EncodedString() }

    func open(_ sealed: JSONValue) -> String? {
        guard let theirs = sealed["from"]?.string.flatMap({ Data(base64Encoded: $0) }),
              let nonce = sealed["nonce"]?.string.flatMap({ Data(base64Encoded: $0) }),
              let box = sealed["box"]?.string.flatMap({ Data(base64Encoded: $0) }), box.count > 16,
              let publicKey = try? P256.KeyAgreement.PublicKey(x963Representation: theirs),
              let secret = try? own.sharedSecretFromKeyAgreement(with: publicKey) else { return nil }
        let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Self.purpose, outputByteCount: 32)
        guard let nonce = try? AES.GCM.Nonce(data: nonce),
              let sealedBox = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: box.dropLast(16), tag: box.suffix(16)),
              let plain = try? AES.GCM.open(sealedBox, using: key) else { return nil }
        return String(data: plain, encoding: .utf8)
    }
}
