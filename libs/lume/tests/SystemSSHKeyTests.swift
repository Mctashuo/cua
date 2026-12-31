import Foundation
import Testing

@testable import lume

// Opt in with a running, trusted guest that already accepts the user's SSH key.
private let sshKeyTestHost = ProcessInfo.processInfo.environment["LUME_TEST_SSH_HOST"]

@Test("Clipboard SSH keys never prompt and keep the guest name out of the options")
func clipboardSSHKeyArguments() throws {
    let client = SystemSSHClient(host: "192.168.64.2", port: 22, user: "-oProxyCommand=x")
    let process = client.makeKeyAuthenticatedProcess()
    let arguments = try #require(process.arguments)
    #expect(process.executableURL?.path == "/usr/bin/ssh")
    #expect(arguments.suffix(4) == ["--", "-oProxyCommand=x@192.168.64.2", "/bin/sh", "-s"])
    #expect(arguments.contains("BatchMode=yes"))
    #expect(arguments.contains("PasswordAuthentication=no"))
    #expect(arguments.contains("StrictHostKeyChecking=yes"))
}

@Test("The user's SSH config cannot redirect or extend a clipboard connection")
func clipboardSSHKeyIgnoresRedirects() throws {
    let config = FileManager.default.temporaryDirectory.appendingPathComponent("ssh-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: config) }
    try """
        Host 192.168.64.*
          HostName 203.0.113.9
          ProxyJump 203.0.113.8
          ForwardAgent yes
          RemoteForward 9999 localhost:22
          ControlMaster auto
          ControlPath /tmp/lume-test-%h
          IdentityFile /tmp/lume-test-key
          StdinNull yes
          ForkAfterAuthentication yes
          RemoteCommand date
          SessionType none
          GSSAPIAuthentication yes
          HostKeyAlias elsewhere
          UserKnownHostsFile /tmp/lume-test-known-hosts
        """.write(to: config, atomically: true, encoding: .utf8)

    // -G prints the resolved options and connects to nothing.
    let process = SystemSSHClient(host: "192.168.64.2").makeKeyAuthenticatedProcess()
    process.arguments = ["-G", "-F", config.path] + (process.arguments ?? [])
    let result = try SystemSSHClient.runCommand(process, timeout: 10)
    let options = result.output.components(separatedBy: "\n")
    #expect(result.exitCode == 0)
    #expect(options.contains("hostname 192.168.64.2"))
    for option in [
        "forwardagent no", "stdinnull no", "forkafterauthentication no", "sessiontype default",
        "gssapiauthentication no", "preferredauthentications publickey",
    ] {
        #expect(options.contains(option), "\(option)")
    }
    #expect(options.contains("identityfile /tmp/lume-test-key"))
    // Trust comes from where the setup command in the message records it.
    #expect(options.contains("hostkeyalias 192.168.64.2"))
    let trust = options.first { $0.hasPrefix("userknownhostsfile ") }
    #expect(trust?.hasSuffix("/.ssh/known_hosts2") == true)
    #expect(trust?.contains("lume-test-known-hosts") == false)
    for option in ["remoteforward ", "proxyjump ", "proxycommand ", "controlpath ", "remotecommand "] {
        #expect(!options.contains { $0.hasPrefix(option) && !$0.hasSuffix(" none") })
    }
}

@Test("A refused SSH key or unknown host key names the setup step")
func clipboardSSHKeySetupMessage() {
    let host = "192.168.64.2"
    let refused = ClipboardWatcher.explained(
        .connectionFailed("lume@192.168.64.2: Permission denied (publickey)."), host: host)
    #expect(refused.localizedDescription.contains("ssh-copy-id -F /dev/null lume@192.168.64.2"))
    #expect(!refused.localizedDescription.contains("ssh-keygen"))
    let untrusted = ClipboardWatcher.explained(
        .connectionFailed("Host key verification failed."), host: host)
    #expect(untrusted.localizedDescription.contains("ssh-keygen -R 192.168.64.2"))
    let other = ClipboardWatcher.explained(.connectionFailed("Connection refused"), host: host)
    #expect(other is SSHError)
}

@Test("Clipboard SSH keys preserve successful stderr output", .enabled(if: sshKeyTestHost != nil))
func clipboardSSHKeyStderr() async throws {
    let client = SystemSSHClient(host: try #require(sshKeyTestHost))
    let result = try await client.executeKeyAuthenticated(command: "printf '42\\n' >&2")
    #expect(result.exitCode == 0)
    #expect(result.output == "42")
}

@Test("Clipboard SSH keys read the actual guest pasteboard generation", .enabled(if: sshKeyTestHost != nil))
func clipboardSSHKeyGuestCounter() async throws {
    // The VM name is an explicit opt-in; no default test touches a real guest.
    let vmName = try #require(ProcessInfo.processInfo.environment["LUME_TEST_SSH_VM"])
    let watcher = ClipboardWatcher(vmName: vmName, storage: nil)
    let generation = try await watcher.vmClipboardChangeCount()
    #expect(generation >= 0)
}

@Test("Clipboard SSH keys transfer data larger than pipe buffers", .enabled(if: sshKeyTestHost != nil))
func clipboardSSHKeyLargeTransfer() async throws {
    let host = try #require(sshKeyTestHost)
    let client = SystemSSHClient(host: host)
    let encoded = Data(repeating: 97, count: 256 * 1024).base64EncodedString()
    let result = try await client.executeKeyAuthenticated(
        command: """
            /usr/bin/base64 -D <<'LUME_TEST_EOF' | /usr/bin/base64 | /usr/bin/tr -d '\\n'
            \(encoded)
            LUME_TEST_EOF
            """,
        timeout: 15
    )
    #expect(result.exitCode == 0)
    #expect(result.output == encoded)
}

@Test("The guest clipboard returns the text and image written to it", .enabled(if: sshKeyTestHost != nil))
func clipboardSSHKeyRoundTrip() async throws {
    // Replaces the guest's clipboard; the host's is not touched.
    let client = SystemSSHClient(host: try #require(sshKeyTestHost))
    let text = Data(String(repeating: "h\u{e9} \u{526a}\u{8d34}\u{677f}\n", count: 20_000).utf8)
    let png = try #require(Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
    for (kind, data, write) in [
        ("TEXT", text, ClipboardWatcher.guestTextWriteCommand(text)),
        ("IMAGE", png, ClipboardWatcher.guestImageWriteCommand(png)),
    ] {
        let written = try await client.executeKeyAuthenticated(
            command: ClipboardWatcher.confirmedWriteCommand(write), timeout: 30)
        #expect(ClipboardWatcher.confirmsWrite(written), "\(kind): \(written.output)")
        let read = try await client.executeKeyAuthenticated(
            command: ClipboardWatcher.guestReadCommand(), timeout: 30)
        let lines = read.output.split(separator: "\n")
        #expect(lines.first.map(String.init) == kind)
        #expect(lines.dropFirst().first.flatMap { Data(base64Encoded: String($0)) } == data)
    }
}

@Test("Clipboard SSH keys respect the command timeout", .enabled(if: sshKeyTestHost != nil))
func clipboardSSHKeyTimeout() async throws {
    let client = SystemSSHClient(host: try #require(sshKeyTestHost))
    do {
        _ = try await client.executeKeyAuthenticated(command: "sleep 10", timeout: 0.1)
        Issue.record("Expected an SSH timeout")
    } catch SSHError.timeout {
        // The timeout must remain distinct from an authentication failure.
    }
}

@Test("Clipboard SSH keys cancel without leaving a transfer running", .enabled(if: sshKeyTestHost != nil))
func clipboardSSHKeyCancellation() async throws {
    let client = SystemSSHClient(host: try #require(sshKeyTestHost))
    let task = Task {
        try await client.executeKeyAuthenticated(command: "sleep 10", timeout: 15)
    }
    try await Task.sleep(for: .milliseconds(100))
    let cancelledAt = Date()
    task.cancel()
    do {
        _ = try await task.value
        Issue.record("Expected cancellation")
    } catch is CancellationError {
        // Cancellation must reach the subprocess rather than wait for timeout.
    }
    #expect(Date().timeIntervalSince(cancelledAt) < 5)
}
