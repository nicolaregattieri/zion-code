// Sparkle EdDSA helper for releases. Run with `swift scripts/sparkle-key.swift <command>`.
//
//   public-key <private-key-file>
//       Prints the SUPublicEDKey that matches a private key file in Sparkle's
//       export format (base64 of a 32-byte seed, or the older 96-byte format).
//   verify <file> <base64-signature> <base64-public-key>
//       Exits 0 only if the signature is a valid Ed25519 signature of the file
//       for that public key, which is the check Sparkle runs on users' machines.
//   generate <private-key-file>
//       Writes a throwaway private key in Sparkle's format and prints its public
//       key. Only for the CI dry run; never used for a real release.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func readKeyFile(_ path: String) -> Data {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read \(path)") }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let data = Data(base64Encoded: trimmed) else { fail("key file is not base64") }
    return data
}

func publicKey(fromPrivate data: Data) -> Data {
    switch data.count {
    case 32:
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else { fail("invalid 32-byte seed") }
        return key.publicKey.rawRepresentation
    case 96:
        // Older Sparkle format: 64-byte expanded private key followed by the 32-byte public key.
        return data.suffix(32)
    default:
        fail("unexpected private key length \(data.count) (expected 32 or 96 bytes)")
    }
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "public-key":
    guard args.count == 2 else { fail("usage: public-key <private-key-file>") }
    print(publicKey(fromPrivate: readKeyFile(args[args.startIndex + 1])).base64EncodedString())
case "verify":
    guard args.count == 4 else { fail("usage: verify <file> <base64-signature> <base64-public-key>") }
    let a = Array(args)
    guard let file = FileManager.default.contents(atPath: a[1]) else { fail("cannot read \(a[1])") }
    guard let sig = Data(base64Encoded: a[2]) else { fail("signature is not base64") }
    guard let pubData = Data(base64Encoded: a[3]),
          let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData) else { fail("invalid public key") }
    guard pub.isValidSignature(sig, for: file) else { fail("signature does NOT match the public key") }
    print("Sparkle signature verified against \(a[3])")
case "generate":
    guard args.count == 2 else { fail("usage: generate <private-key-file>") }
    let key = Curve25519.Signing.PrivateKey()
    let path = args[args.startIndex + 1]
    FileManager.default.createFile(atPath: path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                   attributes: [.posixPermissions: 0o600])
    print(key.publicKey.rawRepresentation.base64EncodedString())
default:
    fail("usage: sparkle-key.swift public-key|verify|generate ...")
}
