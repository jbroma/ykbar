import Testing
@testable import YKBarCore

@Suite("RequesterResolver")
struct RequesterResolverTests {
    @Test func parsesSSHWithOptionsAndRemoteCommand() {
        let argv = ["ssh", "-o", "ControlMaster=auto", "-p", "2222", "-i", "~/.ssh/yk-nano", "deploy@build-01", "uptime"]
        let parsed = RequesterResolver.parseSSHCommand(argv: argv)
        #expect(parsed?.destination == "deploy@build-01")
        #expect(parsed?.remoteCommand == "uptime")
    }

    @Test func resolvesSSHWithAgentAttribution() {
        let chain = [
            ProcessNode(pid: 500, ppid: 400, name: "ssh-sk-helper", executable: "/usr/libexec/ssh-sk-helper", argv: ["ssh-sk-helper"]),
            ProcessNode(pid: 400, ppid: 300, name: "ssh", executable: "/usr/bin/ssh", argv: ["ssh", "build-01"]),
            ProcessNode(pid: 300, ppid: 200, name: "bash", executable: "/bin/bash", argv: ["bash"]),
            ProcessNode(pid: 200, ppid: 1, name: "claude", executable: "/opt/homebrew/bin/claude", argv: ["claude"]),
        ]
        let req = RequesterResolver.resolve(chain: chain)
        #expect(req?.title == "build-01")
        #expect(req?.detail == "ssh")
        #expect(req?.agent == "Claude Code")
        #expect(req?.sourceKind == .ssh)
    }

    @Test func resolvesGitCommitSigningSubject() {
        let chain = [
            ProcessNode(pid: 600, ppid: 500, name: "ssh-keygen", executable: "/usr/bin/ssh-keygen", argv: ["ssh-keygen", "-Y", "sign", "-n", "git"], cwd: "/Users/me/Developer/ykbar"),
            ProcessNode(pid: 500, ppid: 400, name: "git", executable: "/usr/bin/git", argv: ["git", "commit", "-S"], cwd: "/Users/me/Developer/ykbar"),
            ProcessNode(pid: 400, ppid: 1, name: "node", executable: "/opt/homebrew/bin/node", argv: ["node", "/opt/homebrew/bin/codex"]),
        ]
        let req = RequesterResolver.resolve(chain: chain) { cwd in
            #expect(cwd == "/Users/me/Developer/ykbar")
            return GitSignContext(repoName: "ykbar", commitSubject: "feat: add Liquid Glass HUD")
        }
        #expect(req?.title == "feat: add Liquid Glass HUD")
        #expect(req?.detail == "git · ykbar")
        #expect(req?.agent == "Codex")
        #expect(req?.sourceKind == .gitCommit)
    }

    @Test func resolvesBrowserWebAuthn() {
        let chain = [
            ProcessNode(pid: 800, ppid: 1, name: "Google Chrome", executable: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", argv: ["Google Chrome"]),
        ]
        let req = RequesterResolver.resolve(chain: chain)
        #expect(req?.title == "Google Chrome")
        #expect(req?.detail == "WebAuthn")
        #expect(req?.sourceKind == .browser)
    }

    @Test func extractsCommitSubjectSkippingComments() {
        let msg = """

        # Please enter the commit message
        feat: detect YubiKey touch over IOHIDManager

        More body text
        """
        #expect(RequesterResolver.extractCommitSubject(from: msg) == "feat: detect YubiKey touch over IOHIDManager")
        #expect(RequesterResolver.parseCreatorPID("pid 1742, ssh-sk-helper") == 1742)
    }
}
