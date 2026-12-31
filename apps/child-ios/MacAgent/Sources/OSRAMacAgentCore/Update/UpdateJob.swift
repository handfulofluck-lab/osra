import Foundation

/// `osra-agent install-update`: gives the checked package to macOS's `installer`. It is a launchd job of its own,
/// because the package restarts the daemon, and a child of the daemon would end with it (U3).
struct UpdateJob {
    static let label = "com.osratech.agent.update"
    static let daemon = "com.osratech.agent"

    var folder = UpdateFolder()
    var run: (_ program: String, _ arguments: [String]) -> Command.Result = { Command.run($0, $1) }
    var sleep: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    var log: (String) -> Void = AgentLog.write

    private static let step: TimeInterval = 2
    private static let longestWait: TimeInterval = 5 * 60

    /// Called by the daemon. False when launchd did not take the job.
    func launch() async -> Bool {
        let job: [String: Any] = ["Label": Self.label, "RunAtLoad": true,
                                  "ProgramArguments": ["/Library/PrivilegedHelperTools/\(Self.daemon)", "install-update"]]
        guard let plist = try? PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0),
              (try? PrivateFile.write(plist, to: folder.job)) != nil else { return false }
        // The job of the last try stays loaded after its end. `bootstrap` fails until it is gone.
        _ = run("/bin/launchctl", ["bootout", "system/\(Self.label)"])
        for _ in 0..<10 {
            if run("/bin/launchctl", ["bootstrap", "system", folder.job.path]).status == 0 { return true }
            await sleep(1)
        }
        return false
    }

    /// Asked by the daemon. A job that has ended stays loaded, so only its state tells. After a power cut it is gone.
    func isRunning() -> Bool {
        let job = run("/bin/launchctl", ["print", "system/\(Self.label)"])
        return job.status == 0 && job.output.split(separator: "\n").contains {
            $0.trimmingCharacters(in: .whitespaces) == "state = running"
        }
    }

    func install() async -> Int32 {
        // Asked again here: the job starts by itself, and what it installs runs as root.
        guard (try? folder.prepare()) != nil else {
            log("event=update_failed reason=folder")
            return AgentCLI.Exit.failed
        }
        // Without the daemon's word there is nothing to install, whatever lies in the folder.
        guard let wanted = folder.loadMemory().installing else { return AgentCLI.Exit.failed }
        guard folder.holdsOwnPackage(), UpdateDownload.isWhole(folder.package, sha256: wanted.sha256) else { return end(wanted, .wrongFile) }
        log("event=update_installing build=\(wanted.build)")
        guard run("/usr/sbin/installer", ["-pkg", folder.package.path, "-target", "/"]).status == 0 else {
            startWhatIsInstalled()
            return end(wanted, .installerFailed)
        }
        // The new daemon says that it runs by striking the entry out (`Updater.started`).
        var waited: TimeInterval = 0
        while folder.loadMemory().installing != nil {
            guard waited < Self.longestWait else {
                startWhatIsInstalled()
                return end(wanted, .notStarted)
            }
            await sleep(Self.step)
            waited += Self.step
        }
        folder.removePackage()
        return AgentCLI.Exit.ok
    }

    /// Both do nothing when the daemon runs already.
    private func startWhatIsInstalled() {
        _ = run("/bin/launchctl", ["bootstrap", "system", "/Library/LaunchDaemons/\(Self.daemon).plist"])
        _ = run("/bin/launchctl", ["kickstart", "system/\(Self.daemon)"])
    }

    private func end(_ wanted: UpdateMemory.Installing, _ problem: UpdateProblem) -> Int32 {
        folder.removePackage()
        try? folder.save(UpdateFolder.Result(build: wanted.build, problem: problem))
        log("event=update_failed reason=\(problem.rawValue)")
        return AgentCLI.Exit.failed
    }
}
