import Foundation
import CryptoKit

let path = CommandLine.arguments[1]
let encoded = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
guard let seed = Data(base64Encoded: encoded), seed.count == 32 else {
    throw NSError(domain: "ReleaseSigning", code: 1, userInfo: [NSLocalizedDescriptionKey: "签名密钥格式不正确"])
}
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
print(key.publicKey.rawRepresentation.base64EncodedString())
