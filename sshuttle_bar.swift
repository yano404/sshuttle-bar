import Cocoa
import Foundation

// MARK: - Config

struct HostConfig: Codable {
    let name: String
    let host: String
    let subnets: [String]
    let sshPort: Int?
    let extraArgs: [String]?
    let auth: String?  // "touchid" or "password" (default: "touchid")

    enum CodingKeys: String, CodingKey {
        case name, host, subnets
        case sshPort = "ssh_port"
        case extraArgs = "extra_args"
        case auth
    }
}

struct Config: Codable {
    let hosts: [HostConfig]
}

func loadConfig() -> Config {
    let configPath = NSString(string: "~/.config/sshuttle-bar/config.json").expandingTildeInPath
    let configURL = URL(fileURLWithPath: configPath)

    let defaultConfig = Config(hosts: [
        HostConfig(name: "Example Server", host: "user@example.com", subnets: ["0/0"], sshPort: 22, extraArgs: [], auth: "touchid")
    ])

    if !FileManager.default.fileExists(atPath: configPath) {
        try? FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(defaultConfig) {
            try? data.write(to: configURL)
        }
        let alert = NSAlert()
        alert.messageText = "設定ファイルを作成しました"
        alert.informativeText = "\(configPath)\nを編集して接続先を設定してください。"
        alert.runModal()
        NSWorkspace.shared.open(configURL)
        return defaultConfig
    }

    guard let data = try? Data(contentsOf: configURL),
          let config = try? JSONDecoder().decode(Config.self, from: data) else {
        return defaultConfig
    }
    return config
}

// MARK: - App Delegate

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var sshuttleProcess: Process?
    var currentHostName: String?
    var config: Config!
    var tempSshConfigPath: String?
    var askpassScriptPath: String?

    // MARK: - Logging

    func log(_ message: String) {
        let logPath = "/tmp/sshuttle_bar.log"
        let line = "\(Date()): \(message)\n"
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logPath) {
                if let handle = FileHandle(forWritingAtPath: logPath) {
                    handle.seekToEndOfFile()
                    handle.write(data)
                    handle.closeFile()
                }
            } else {
                try? data.write(to: URL(fileURLWithPath: logPath))
            }
        }
    }

    // MARK: - Setup

    func applicationDidFinishLaunching(_ notification: Notification) {
        config = loadConfig()
        setupAskpassScript()

        // Regular 起動後に Accessory へ切り替え（Dock 非表示）。LSUIElement は使わない
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = true
        updateIcon(connected: false)
        buildMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminateProcess()
        removeAskpassScript()
    }

    // パスワードダイアログ（password認証用）
    func askPasswordDialog(for hostName: String) -> String? {
        let script = """
        tell application "System Events"
            activate
        end tell
        display dialog "\(hostName) に接続するためにパスワードを入力してください。" ¬
            with title "sshuttle - 認証" ¬
            with hidden answer ¬
            default answer "" ¬
            buttons {"キャンセル", "OK"} ¬
            default button "OK"
        text returned of result
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", script]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        try? task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // sudo -A 用ASKPASSスクリプトを生成（Touch ID 失敗時のフォールバック）
    // アプリ起動中は常に残す（切断時に消すと再接続で sudo が失敗する）
    @discardableResult
    func setupAskpassScript() -> Bool {
        let scriptPath = "/tmp/sshuttle_askpass_\(ProcessInfo.processInfo.processIdentifier).sh"
        if let existing = askpassScriptPath,
           FileManager.default.isExecutableFile(atPath: existing) {
            return true
        }
        let script = """
        #!/bin/bash
        /usr/bin/osascript \
          -e 'Tell application "System Events" to display dialog "sshuttle: sudo認証が必要です" with title "sshuttle" with hidden answer default answer "" buttons {"キャンセル", "OK"} default button "OK"' \
          -e 'text returned of result' 2>/dev/null
        """
        do {
            try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
            guard FileManager.default.isExecutableFile(atPath: scriptPath) else {
                log("ASKPASS作成失敗: \(scriptPath)")
                return false
            }
            askpassScriptPath = scriptPath
            return true
        } catch {
            log("ASKPASS作成エラー: \(error)")
            askpassScriptPath = nil
            return false
        }
    }

    func removeAskpassScript() {
        if let path = askpassScriptPath {
            try? FileManager.default.removeItem(atPath: path)
            askpassScriptPath = nil
        }
    }

    /// pam_tid で Touch ID 認証し、sudo の認証キャッシュを通す。
    /// メニューバーアプリから直接 `sudo -A` すると指紋 UI が出ずパスワードに落ちるため、
    /// 先に PTY 付きで `sudo -v` する。
    func authenticateViaTouchID() -> Bool {
        // 既に sudo キャッシュが有効なら何もしない
        let cached = Process()
        cached.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        cached.arguments = ["-n", "true"]
        cached.standardInput = FileHandle.nullDevice
        cached.standardOutput = FileHandle.nullDevice
        cached.standardError = FileHandle.nullDevice
        try? cached.run()
        cached.waitUntilExit()
        if cached.terminationStatus == 0 { return true }

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        let task = Process()
        // script で疑似端末を付け、pam_tid が Touch ID ダイアログを出せるようにする
        task.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        task.arguments = ["-q", "/dev/null", "/usr/bin/sudo", "-v"]
        task.standardInput = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            log("Touch ID認証起動エラー: \(error)")
            NSApp.setActivationPolicy(.accessory)
            return false
        }

        NSApp.setActivationPolicy(.accessory)
        let ok = task.terminationStatus == 0
        if !ok { log("Touch ID認証失敗 (status=\(task.terminationStatus))") }
        return ok
    }

    // MARK: - SSH Config

    // Include行を除いたssh configを一時ファイルに生成（rootでも読めるよう644）
    func buildSshCmd(sshPort: Int?) -> String {
        let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
        let sshConfigPath = "\(homeDir)/.ssh/config"

        var filteredLines: [String] = []
        if let content = try? String(contentsOfFile: sshConfigPath, encoding: .utf8) {
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces).lowercased()
                // Include行をスキップ
                if trimmed.hasPrefix("include") {
                    continue
                }
                // IdentityFile の ~ を絶対パスに展開（rootで実行されるため）
                if trimmed.hasPrefix("identityfile") {
                    let expanded = line.replacingOccurrences(of: "~", with: homeDir)
                    filteredLines.append(expanded)
                    continue
                }
                filteredLines.append(line)
            }
        }

        let tmpPath = "/tmp/sshuttle_ssh_config_\(ProcessInfo.processInfo.processIdentifier)_\(UUID().uuidString.prefix(8))"
        let tmpContent = filteredLines.joined(separator: "\n")
        try? tmpContent.write(toFile: tmpPath, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: tmpPath)
        // 再接続時の非同期cleanupで新ファイルを消さないよう、旧configだけ先に片付ける
        if let oldPath = tempSshConfigPath, oldPath != tmpPath {
            try? FileManager.default.removeItem(atPath: oldPath)
        }
        tempSshConfigPath = tmpPath

        // ユーザーのknown_hostsをsudo実行時にも参照させる
        let knownHostsPath = "\(homeDir)/.ssh/known_hosts"
        var cmd = "ssh -F \(tmpPath) -o UserKnownHostsFile=\(knownHostsPath) -o StrictHostKeyChecking=accept-new"
        if let port = sshPort, port != 22 {
            cmd += " -p \(port)"
        }
        return cmd
    }

    // MARK: - Menu

    func updateIcon(connected: Bool) {
        guard let button = statusItem.button else { return }
        let symbolName = connected ? "link" : "link.badge.plus"
        if let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: "sshuttle"),
           let image = base.withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) {
            image.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.title = ""
        } else {
            button.image = nil
            button.title = connected ? "🔗" : "🔗+"
        }
        button.toolTip = connected ? "sshuttle: 接続中" : "sshuttle bar"
        statusItem.isVisible = true
    }

    func buildMenu() {
        let menu = NSMenu()

        let statusMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        let combined = NSMutableAttributedString()
        if let name = currentHostName {
            combined.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemGreen]))
            combined.append(NSAttributedString(string: "接続中: \(name)"))
        } else {
            combined.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: NSColor.systemGray]))
            combined.append(NSAttributedString(string: "未接続"))
        }
        statusMenuItem.attributedTitle = combined
        menu.addItem(statusMenuItem)
        menu.addItem(.separator())

        for host in config.hosts {
            let item = NSMenuItem(title: "接続: \(host.name)", action: #selector(connectHost(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = host
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "切断", action: #selector(disconnect), keyEquivalent: "d").also { $0.target = self })
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "設定ファイルを開く", action: #selector(openConfig), keyEquivalent: ",").also { $0.target = self })
        menu.addItem(NSMenuItem(title: "設定を再読み込み", action: #selector(reloadConfig), keyEquivalent: "r").also { $0.target = self })
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        self.statusItem.menu = menu
    }

    // MARK: - Connect

    @objc func connectHost(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? HostConfig else { return }

        if sshuttleProcess != nil { terminateProcess() }

        let sshuttlePaths = ["/usr/local/bin/sshuttle", "/opt/homebrew/bin/sshuttle", "/usr/bin/sshuttle"]
        guard let sshuttlePath = sshuttlePaths.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            showAlert(title: "sshuttleが見つかりません", message: "pip3 install sshuttle または brew install sshuttle でインストールしてください。")
            return
        }

        var sshuttleArgs = ["-r", host.host] + host.subnets
        let sshCmd = buildSshCmd(sshPort: host.sshPort)
        sshuttleArgs += ["--ssh-cmd", sshCmd]
        if let extra = host.extraArgs { sshuttleArgs += extra }

        let useTouchID = (host.auth ?? "touchid") == "touchid"
        log("接続開始: \(host.name) [auth: \(useTouchID ? "touchid" : "password")]")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"

        if useTouchID {
            // 先に Touch ID で sudo -v（キャッシュ）。失敗時のみパスワード ASKPASS にフォールバック
            if authenticateViaTouchID() {
                process.arguments = [sshuttlePath] + sshuttleArgs
            } else {
                guard setupAskpassScript(), let askpass = askpassScriptPath else {
                    showAlert(title: "接続エラー", message: "sudo認証に失敗しました。")
                    return
                }
                process.arguments = ["-A", sshuttlePath] + sshuttleArgs
                env["SUDO_ASKPASS"] = askpass
            }
        } else {
            // パスワード: osascriptダイアログ → sudo -S
            guard let password = askPasswordDialog(for: host.name) else { return }
            process.arguments = ["-S", sshuttlePath] + sshuttleArgs
            let inputPipe = Pipe()
            process.standardInput = inputPipe
            let passwordData = (password + "\n").data(using: .utf8)!
            inputPipe.fileHandleForWriting.write(passwordData)
            inputPipe.fileHandleForWriting.closeFile()
        }
        process.environment = env

        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.sshuttleProcess = nil
                self?.currentHostName = nil
                self?.updateIcon(connected: false)
                self?.buildMenu()
            }
        }

        // 標準エラーをキャプチャしてアラート表示
        let errPipe = Pipe()
        process.standardError = errPipe

        do {
            try process.run()
            sshuttleProcess = process
            currentHostName = host.name
            updateIcon(connected: true)
            buildMenu()

            // 起動後しばらく待って即終了していないか確認
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self = self else { return }
                if !process.isRunning {
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let errMsg = String(data: errData, encoding: .utf8) ?? "(不明なエラー)"
                    DispatchQueue.main.async {
                        self.sshuttleProcess = nil
                        self.currentHostName = nil
                        self.updateIcon(connected: false)
                        self.buildMenu()
                        self.showAlert(title: "接続に失敗しました", message: errMsg.isEmpty ? "プロセスが即終了しました" : errMsg)
                    }
                }
            }
        } catch {
            log("起動エラー: \(error)")
            showAlert(title: "接続エラー", message: error.localizedDescription)
        }
    }

    @objc func disconnect() {
        terminateProcess()
        currentHostName = nil
        updateIcon(connected: false)
        buildMenu()
    }

    func terminateProcess() {
        guard let process = sshuttleProcess else { return }
        sshuttleProcess = nil
        // 切断時点のパスをキャプチャ（再接続で新configが作られても旧ファイルだけ消す）
        let configPath = tempSshConfigPath
        tempSshConfigPath = nil
        // バックグラウンドで終了を待つ（メインスレッドをブロックしない）
        DispatchQueue.global().async {
            process.terminate()
            process.waitUntilExit()
            if let path = configPath {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
    }

    // MARK: - Misc

    @objc func openConfig() {
        let path = NSString(string: "~/.config/sshuttle-bar/config.json").expandingTildeInPath
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc func reloadConfig() {
        config = loadConfig()
        buildMenu()
    }

    func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

// MARK: - Helper

extension NSMenuItem {
    func also(_ block: (NSMenuItem) -> Void) -> NSMenuItem {
        block(self)
        return self
    }
}

// MARK: - Main

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
