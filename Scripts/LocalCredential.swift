import AppKit
import Security

let match: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "app.starleaf.explore.oauth.build",
    kSecAttrAccount as String: "GitBook-iOS-zhulin025",
]
func valid(_ s: String) -> Bool {
    (32...128).contains(s.count) && s.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter || $0 == "_") }
}
func read() -> Data? {
    var data: CFTypeRef?
    var q = match
    q[kSecReturnData as String] = true
    if SecItemCopyMatching(q as CFDictionary, &data) == errSecSuccess,
        let d = data as? Data, let str = String(data: d, encoding: .utf8), valid(str)
    {
        return d
    }
    return nil
}
let args = CommandLine.arguments
if args.count == 3 && args[1] == "export" {
    guard let data = read(), args[2].hasSuffix("/GitBook.app/GitBookOAuth.dat") else { exit(1) }
    try data.write(to: URL(fileURLWithPath: args[2]), options: .atomic)
    exit(0)
}
if args.count == 2 && args[1] == "status" {
    print(read() == nil ? "unconfigured" : "configured")
    exit(0)
}
if args.count == 2 && args[1] == "import" {
    guard read() == nil else {
        print("already configured")
        exit(1)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let alert = NSAlert()
    alert.messageText = "GitBook · 导入网页登录配置"
    alert.informativeText = "保存到此 Mac 的登录钥匙串，供 GitBook 真机构建使用。"
    let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 26))
    input.placeholderString = "GitBook OAuth Client Secret"
    alert.accessoryView = input
    alert.addButton(withTitle: "存入钥匙串")
    alert.addButton(withTitle: "取消")
    alert.window.initialFirstResponder = input
    app.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { exit(1) }
    let s = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    input.stringValue = ""
    guard valid(s) else {
        print("invalid format")
        exit(1)
    }
    var q = match
    q[kSecValueData as String] = Data(s.utf8)
    let code = SecItemAdd(q as CFDictionary, nil)
    guard code == errSecSuccess, read() == Data(s.utf8) else {
        print("error \(code)")
        exit(1)
    }
    print("configured")
    exit(0)
}
exit(1)
