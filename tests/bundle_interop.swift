// Not part of the apps: tests/test_bundle_interop.sh compiles it with shared/*.swift, to check that the Android and
// desktop app's .vpnsync files (multiplatform/…/ServerBundle.kt) and the Apple apps' open in each other.
//
//   bundle_interop seal FILE        writes the fixture, sealed with the fixture's passphrase
//   bundle_interop open FILE [DATE] opens FILE with the passphrase typed loosely, checks every field (and the export date)
import Foundation

@main
enum BundleInterop {
    static let passphrase = "ABCD-EFGH-JKLM-NPQR"
    static let typed = "abcd efgh jklm npqr"

    static let servers = [
        ExportedServer(name: "tokyo", host: "tokyo.example.com", user: "ubuntu", port: 22, jump: nil, privateIP: nil,
                       lastIP: "203.0.113.7", hostKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeHostKeyForTheInteropTestOnly0000000",
                       key: "-----BEGIN OPENSSH PRIVATE KEY-----\nAAAAfakeAAAA/+==\n-----END OPENSSH PRIVATE KEY-----\n",
                       altPort: 8447, region: "ap-northeast-1", instance: "Tokyo-1"),
        ExportedServer(name: "東京-内网 \"b\"", host: "10.0.0.5", user: "root", port: 2222, jump: "tokyo", privateIP: "10.0.0.5",
                       lastIP: nil, hostKey: "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYFake",
                       key: "-----BEGIN OPENSSH PRIVATE KEY-----\nBBBB\\path\n-----END OPENSSH PRIVATE KEY-----",
                       provider: "hetzner", providerID: "12345678"),
    ]
    static let aws = AWSKey(keyID: "AKIAEXAMPLE", secret: "wJalr/EXAMPLE+KEY")
    static let tokens = ["hetzner": "hz-token", "vultr": "vu-token"]

    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else { fail("usage: bundle_interop seal|open FILE [DATE]") }
        let url = URL(fileURLWithPath: args[2])
        switch args[1] {
        case "seal":
            try ServerBundle.seal(servers, aws: aws, tokens: tokens, passphrase: passphrase).write(to: url)
            print("sealed \(url.path)")
        case "open":
            let p = try ServerBundle.open(try Data(contentsOf: url), passphrase: typed)
            guard p.servers == servers else { fail("servers differ:\n\(p.servers)") }
            guard p.aws == aws else { fail("aws differs: \(String(describing: p.aws))") }
            guard p.tokens == tokens else { fail("tokens differ: \(String(describing: p.tokens))") }
            let date = ISO8601DateFormatter().string(from: p.exported)
            if args.count > 3, date != args[3] { fail("exported \(date), expected \(args[3])") }
            do {
                _ = try ServerBundle.open(try Data(contentsOf: url), passphrase: "ABCD-EFGH-JKLM-NPQX")
                fail("a wrong passphrase opened it")
            } catch ServerBundleError.wrongPassphrase {}
            print("opened \(url.lastPathComponent): \(p.servers.count) servers, aws, \(p.tokens?.count ?? 0) tokens, exported \(date)")
        default:
            fail("usage: bundle_interop seal|open FILE [DATE]")
        }
    }

    static func fail(_ s: String) -> Never {
        FileHandle.standardError.write(Data("bundle_interop: \(s)\n".utf8))
        exit(1)
    }
}
