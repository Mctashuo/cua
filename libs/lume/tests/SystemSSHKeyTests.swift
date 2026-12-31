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
    task.cancel()
    do {
        _ = try await task.value
        Issue.record("Expected cancellation")
    } catch is CancellationError {
        // Cancellation must reach the subprocess rather than wait for timeout.
    }
}
