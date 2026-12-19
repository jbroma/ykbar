import Darwin
import Foundation
import IOKit.hid
import YKBarCore

/// Reads live process metadata from macOS (IORegistry, proc_pidinfo, KERN_PROCARGS2)
/// and delegates pure parsing to `YKBarCore.RequesterResolver`.
enum ProcessInspector {
    /// Returns PIDs of processes currently holding an IOHIDUserClient on `device`, excluding this app.
    static func fidoClientPIDs(for device: IOHIDDevice) -> [Int32] {
        var iterator = io_iterator_t()
        let service = IOHIDDeviceGetService(device)
        guard service != 0,
              IORegistryEntryGetChildIterator(service, kIOServicePlane, &iterator) == KERN_SUCCESS
        else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        let selfPID = getpid()
        var pids: [Int32] = []
        var child = IOIteratorNext(iterator)
        while child != 0 {
            if let creator = IORegistryEntryCreateCFProperty(
                child,
                "IOUserClientCreator" as CFString,
                nil,
                0
            )?.takeRetainedValue() as? String,
               let pid = RequesterResolver.parseCreatorPID(creator),
               pid != selfPID
            {
                pids.append(pid)
            }
            IOObjectRelease(child)
            child = IOIteratorNext(iterator)
        }
        return pids
    }

    /// Finds processes currently connected to a `S.gpg-agent` Unix domain socket.
    static func gpgAgentClientPIDs() -> [Int32] {
        let uid = getuid()
        let byteCount = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard byteCount > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(byteCount) / MemoryLayout<Int32>.stride)
        let actual = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, byteCount))
            / MemoryLayout<Int32>.stride
        guard actual > 0 else { return [] }

        let selfPID = getpid()
        return pids.prefix(actual).filter { pid in
            guard pid > 0, pid != selfPID else { return false }
            guard let info = bsdInfo(pid) else { return false }
            let name = cString(info.pbi_name)
            if name == "gpg-agent" || name == "scdaemon" { return false }
            return hasGPGAgentSocket(pid)
        }
    }

    /// Resolves a human-readable `TouchRequester` from candidate client PIDs.
    static func resolveRequester(candidatePIDs: [Int32]) -> TouchRequester? {
        let scored = candidatePIDs.compactMap { pid -> (Int32, UInt64, UInt64)? in
            guard let info = bsdInfo(pid) else { return nil }
            return (pid, info.pbi_start_tvsec, info.pbi_start_tvusec)
        }
        guard let newest = scored.max(by: { ($0.1, $0.2) < ($1.1, $1.2) }) else {
            return nil
        }

        let chain = buildProcessChain(startingAt: newest.0)
        return RequesterResolver.resolve(chain: chain, gitContext: readGitSignContext(at:))
    }

    private static func buildProcessChain(startingAt leafPID: Int32) -> [ProcessNode] {
        var nodes: [ProcessNode] = []
        var visited: Set<Int32> = []
        var pid = leafPID

        while pid > 1, !visited.contains(pid), nodes.count < 16 {
            visited.insert(pid)
            guard let info = bsdInfo(pid) else { break }
            let name = cString(info.pbi_name)
            let args = processArgs(pid)
            let executable = args?.executable ?? processPath(pid) ?? name
            let argv = args?.argv ?? [name]
            let cwd = nodes.count < 4 ? processCWD(pid) : nil

            nodes.append(
                ProcessNode(
                    pid: pid,
                    ppid: Int32(info.pbi_ppid),
                    name: name,
                    executable: executable,
                    argv: argv,
                    cwd: cwd
                )
            )
            pid = Int32(info.pbi_ppid)
        }
        return nodes
    }

    private static func readGitSignContext(at directory: String) -> GitSignContext? {
        let fm = FileManager.default
        var current = URL(fileURLWithPath: directory).standardizedFileURL

        for _ in 0..<12 {
            let dotGit = current.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
                let gitDir: URL
                if isDir.boolValue {
                    gitDir = dotGit
                } else if let text = try? String(contentsOf: dotGit, encoding: .utf8),
                          text.hasPrefix("gitdir:")
                {
                    let rel = text.dropFirst("gitdir:".count)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    gitDir = URL(fileURLWithPath: rel, relativeTo: current).standardizedFileURL
                } else {
                    return GitSignContext(repoName: current.lastPathComponent, commitSubject: nil)
                }

                let messagePaths = [
                    "rebase-merge/message",
                    "MERGE_MSG",
                    "COMMIT_EDITMSG",
                ]
                for rel in messagePaths {
                    let msgURL = gitDir.appendingPathComponent(rel)
                    if let content = try? String(contentsOf: msgURL, encoding: .utf8),
                       let subject = RequesterResolver.extractCommitSubject(from: content)
                    {
                        return GitSignContext(repoName: current.lastPathComponent, commitSubject: subject)
                    }
                }
                return GitSignContext(repoName: current.lastPathComponent, commitSubject: nil)
            }

            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    private static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func processPath(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return nil }
        return String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func processCWD(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = cString(info.pvi_cdir.vip_path)
        return path.isEmpty ? nil : path
    }

    private static func processArgs(_ pid: Int32) -> (executable: String, argv: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }

        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        guard argc > 0, argc < 4096 else { return nil }

        // After argc (4 bytes): exec_path, one or more NUL bytes, then argv[0..argc-1] NUL-separated.
        var cursor = 4
        guard let execEnd = buf[cursor..<size].firstIndex(of: 0) else { return nil }
        let executable = String(decoding: buf[cursor..<execEnd], as: UTF8.self)
        cursor = execEnd
        while cursor < size, buf[cursor] == 0 {
            cursor += 1
        }

        var argv: [String] = []
        argv.reserveCapacity(Int(argc))
        while cursor < size, argv.count < Int(argc) {
            let nextNull = buf[cursor..<size].firstIndex(of: 0) ?? size
            argv.append(String(decoding: buf[cursor..<nextNull], as: UTF8.self))
            cursor = nextNull + 1
        }
        return (executable, argv)
    }

    private static func hasGPGAgentSocket(_ pid: Int32) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride)
        let filled = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, size)) / stride
        for fd in fds.prefix(filled) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var sinfo = socket_fdinfo()
            let sSize = Int32(MemoryLayout<socket_fdinfo>.size)
            if proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &sinfo, sSize) == sSize,
               sinfo.psi.soi_family == AF_UNIX
            {
                let path = cString(sinfo.psi.soi_proto.pri_un.unsi_caddr.ua_sun.sun_path)
                if path.contains("/S.gpg-agent") {
                    return true
                }
            }
        }
        return false
    }

    private static func cString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
