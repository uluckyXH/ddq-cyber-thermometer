import Darwin
import Foundation

/// Resolve only ranked processes when a snapshot is requested. No argument lists, environment
/// variables or file contents are read. Paths are used locally and never leave this resolver.
enum ProcessOrigin {
    static func lookup(_ row: Contributor) -> String? {
        guard row.id > 1, let birth = row.startedAt, birth > 0, start(row.id) == birth else { return nil }
        let path = executable(row.id)
        let runtime = isRuntime(row.name)
        var app = application(in: path)
        var project: String?
        if runtime {
            if app?.caseInsensitiveCompare(row.name) == .orderedSame { app = nil }
            project =
                projectName(in: path, executable: true)
                ?? projectName(in: workingDirectory(row.id))
            var child = row.id
            // Follow a shell or a package runner to the launching application, if visible.
            for _ in 0..<5 {
                guard app == nil else { break }
                guard let parent = parentPID(child), parent > 1, parent != child,
                    let parentBirth = start(parent), parentBirth <= birth
                else { break }
                app = application(in: executable(parent))
                child = parent
            }
        }
        guard start(row.id) == birth else { return nil }
        return label(application: app, project: project, process: row.name)
    }

    static func label(application: String?, project: String?, process: String) -> String? {
        let app = application.flatMap { $0.caseInsensitiveCompare(process) == .orderedSame ? nil : $0 }
        let parts = [project.map { "项目 · " + $0 }, app].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func isRuntime(_ name: String) -> Bool {
        let n = name.lowercased()
        return [
            "node", "nodejs", "bun", "deno", "electron", "java", "ruby", "php", "tsx", "uv", "npm", "pnpm",
            "yarn",
        ].contains(n)
            || (n.hasPrefix("python") && n.dropFirst(6).allSatisfy { $0.isNumber || $0 == "." })
    }

    static func application(in path: String) -> String? {
        let parts = path.split(separator: "/")
        for (i, part) in parts.enumerated()
        where part.hasSuffix(".app") && i + 1 < parts.count && parts[i + 1] == "Contents" {
            return safeLabel(part.dropLast(4))
        }
        return nil
    }

    static func projectName(in path: String, executable: Bool = false) -> String? {
        let parts = path.split(separator: "/")
        guard !parts.isEmpty, !parts.contains("Contents"), !parts.contains("Library") else { return nil }
        // Only a known workspace or a local dependency environment is evidence for a project.
        let roots: Set<Substring> = [
            "Repositories", "repositories", "repos", "Repos", "projects", "Projects", "workspace",
            "Workspace", "workspaces", "Workspaces", "Developer", "Development", "dev", "Code", "代码", "项目",
        ]
        let environment = parts.firstIndex(where: { ["node_modules", ".venv", "venv"].contains($0) })
        // A globally installed interpreter under e.g. dev/runtimes is not a project.
        if executable && environment == nil { return nil }
        let directory = parts.prefix(environment ?? parts.count)
        if let i = directory.lastIndex(where: { roots.contains($0) }), i + 1 < directory.count,
            !(i == 1 && directory[0] == "Users")
        {
            return safeLabel(directory[i + 1])
        }
        if let i = environment, i > 0 {
            let parent = parts[i - 1]
            if ["lib", "local", "usr", "opt", "bin", "share", "global"].contains(parent)
                || (i >= 2 && parts[i - 2] == "Users")
            {
                return nil
            }
            return safeLabel(parent)
        }
        return nil
    }

    private static func safeLabel(_ part: Substring) -> String? {
        guard !part.isEmpty, part.first != ".", !part.contains("@"), !part.contains(":"),
            !part.contains("\\"), !part.contains("/"), !part.contains("="), part.count <= 48,
            !part.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return String(part)
    }

    private static func start(_ pid: Int32) -> UInt64? {
        var info = rusage_info_v2()
        let rc = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard rc == 0, info.ri_proc_exit_abstime == 0 else { return nil }
        return info.ri_proc_start_abstime
    }

    private static func executable(_ pid: Int32) -> String {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)).prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func workingDirectory(_ pid: Int32) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func parentPID(_ pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(exactly: info.pbi_ppid)
    }
}
