import CryptoKit
import Foundation

// What the settings panel does before it hands over the API key: seals it for the key the plugin gave. For the tests.
let their = try P256.KeyAgreement.PublicKey(x963Representation: Data(base64Encoded: CommandLine.arguments[1])!)
let own = P256.KeyAgreement.PrivateKey()
let key = try own.sharedSecretFromKeyAgreement(with: their)
    .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("House Touch API key".utf8), outputByteCount: 32)
let box = try AES.GCM.seal(Data(CommandLine.arguments[2].utf8), using: key)
let parts = ["from": own.publicKey.x963Representation, "nonce": Data(box.nonce), "box": box.ciphertext + box.tag].mapValues { $0.base64EncodedString() }
print(String(decoding: try JSONSerialization.data(withJSONObject: parts), as: UTF8.self))
