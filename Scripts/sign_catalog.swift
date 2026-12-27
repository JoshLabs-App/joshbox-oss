import CryptoKit
import Foundation

// 用法:
//   swift Scripts/sign_catalog.swift pubkey
//   swift Scripts/sign_catalog.swift sign <canonical_message_file>
//   swift Scripts/sign_catalog.swift create-key --i-understand-new-key-breaks-clients
//
// 找不到私钥一律报错退出，绝不悄悄新建（新钥匙会让所有已装客户端拒收更新）。
// 只有显式带 create-key 与确认参数才会新建，且不会覆盖已存在的钥匙文件。

let fm = FileManager.default
// 优先认环境变量 HOME（测试用临时 HOME 隔离真实钥匙目录）；没有才取系统账户的家目录
let homeURL = ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    ?? fm.homeDirectoryForCurrentUser
let keyDir = homeURL
    .appendingPathComponent(".config", isDirectory: true)
    .appendingPathComponent("joshbox", isDirectory: true)
let privKeyURL = keyDir.appendingPathComponent("catalog_ed25519.key")

struct SigningKeyError: Error, CustomStringConvertible {
    let description: String
}

func hexString(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

func loadPrivateKey() throws -> Curve25519.Signing.PrivateKey {
    if let envHex = ProcessInfo.processInfo.environment["JOSHBOX_SIGNING_KEY_HEX"] {
        guard let data = Data(hexString: envHex.trimmingCharacters(in: .whitespacesAndNewlines)), data.count == 32 else {
            throw SigningKeyError(description: "环境变量 JOSHBOX_SIGNING_KEY_HEX 不是 32 字节十六进制，已中止（不会改用别的钥匙）")
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
    }
    guard fm.fileExists(atPath: privKeyURL.path) else {
        throw SigningKeyError(description: """
            找不到签名私钥：\(privKeyURL.path)
            已中止，没有生成任何文件。请从备份恢复这把钥匙；公钥已写死在所有客户端里，换钥匙等于全体用户收不到更新。
            """)
    }
    let hex = try String(contentsOf: privKeyURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let data = Data(hexString: hex), data.count == 32 else {
        throw SigningKeyError(description: "签名私钥文件格式不对（需要 32 字节十六进制）：\(privKeyURL.path)，已中止")
    }
    return try Curve25519.Signing.PrivateKey(rawRepresentation: data)
}

/// 仅限显式 create-key 命令调用。
func createPrivateKey() throws -> Curve25519.Signing.PrivateKey {
    fputs("警告：新钥匙会让所有已装客户端拒收更新（公钥写死在 Mac 与 Windows 安装包里）。\n", stderr)
    if fm.fileExists(atPath: privKeyURL.path) {
        throw SigningKeyError(description: "钥匙文件已存在，拒绝覆盖：\(privKeyURL.path)")
    }
    try fm.createDirectory(at: keyDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let priv = Curve25519.Signing.PrivateKey()
    try hexString(priv.rawRepresentation).write(to: privKeyURL, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: privKeyURL.path)
    return priv
}

extension Data {
    init?(hexString: String) {
        let len = hexString.count
        guard len % 2 == 0 else { return nil }
        var data = Data(capacity: len / 2)
        var index = hexString.startIndex
        for _ in 0..<(len / 2) {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        self = data
    }
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: sign_catalog.swift <pubkey | sign <file> | create-key --i-understand-new-key-breaks-clients>\n", stderr)
    exit(1)
}

do {
    switch args[1] {
    case "create-key":
        guard args.count >= 3, args[2] == "--i-understand-new-key-breaks-clients" else {
            fputs("新建钥匙必须显式带 --i-understand-new-key-breaks-clients。警告：新钥匙会让所有已装客户端拒收更新。\n", stderr)
            exit(1)
        }
        let priv = try createPrivateKey()
        print(hexString(priv.publicKey.rawRepresentation))
    case "pubkey":
        let priv = try loadPrivateKey()
        print(hexString(priv.publicKey.rawRepresentation))
    case "sign":
        guard args.count >= 3 else {
            fputs("Missing message file path\n", stderr)
            exit(1)
        }
        let priv = try loadPrivateKey()
        let pubHex = hexString(priv.publicKey.rawRepresentation)
        let msg = try Data(contentsOf: URL(fileURLWithPath: args[2]))
        let sig = try priv.signature(for: msg)
        print("\(pubHex):\(hexString(sig))")
    default:
        fputs("Unknown command: \(args[1])\n", stderr)
        exit(1)
    }
} catch {
    fputs("sign_catalog error: \(error)\n", stderr)
    exit(1)
}
