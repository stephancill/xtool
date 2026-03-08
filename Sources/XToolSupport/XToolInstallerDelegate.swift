import Foundation
import XKit
import ConcurrencyExtras

final class XToolAuthDelegate: TwoFactorAuthDelegate {
    func fetchCode() async -> String? {
        try? await Console.prompt("Code: ")
    }
}

actor XToolInstallerDelegate: IntegratedInstallerDelegate {
    struct StatusSnapshot: Sendable {
        let stage: String?
        let progressPercent: Int?
        let updatedAt: Date?
    }

    init() {}

    private let updateTask = LockIsolated<Task<Void, Never>?>(nil)
    private let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    nonisolated func setPresentedMessage(_ message: IntegratedInstaller.Message?) {
        let text: String
        switch message {
        case .pairDevice:
            text = "Please tap 'trust' on your device..."
        case .unlockDevice:
            text = "Please unlock your device..."
        case nil:
            text = "Continuing..."
        }
        print("\n\(text)", terminator: "")
        fflush(stdoutSafe)
    }

    var prevStage: String?
    var prevProgressPercent: Int?
    var lastUpdateAt: Date?
    private let statusSnapshot = LockIsolated(StatusSnapshot(stage: nil, progressPercent: nil, updatedAt: nil))

    private func formatProgress(_ progressPercent: Int) -> String {
        if progressPercent < 10 {
            return "  \(progressPercent)%"
        } else if progressPercent < 100 {
            return " \(progressPercent)%"
        }
        return "\(progressPercent)%"
    }

    private func stagePrefix(stage: String, now: Date) -> String {
        let timestamp = timestampFormatter.string(from: now)
        if stage.caseInsensitiveCompare("Verifying") == .orderedSame,
           let lastUpdateAt
        {
            let delta = String(format: "%.1fs", now.timeIntervalSince(lastUpdateAt))
            return "[\(timestamp)] [\(stage)] (+\(delta))"
        }
        return "[\(timestamp)] [\(stage)]"
    }

    private func _installerDidUpdate(toStage stage: String, progress: Double?) {
        let now = Date()
        let prefix = stagePrefix(stage: stage, now: now)
        let progressPercent = progress.map { Int($0 * 100) }
        let progressText = progressPercent.map(formatProgress)

        defer {
            prevStage = stage
            prevProgressPercent = progressPercent
            lastUpdateAt = now
            statusSnapshot.withValue { snapshot in
                snapshot = StatusSnapshot(stage: stage, progressPercent: progressPercent, updatedAt: now)
            }
        }

        if stage != prevStage {
            if let progressText {
                print("\n\(prefix) \(progressText)", terminator: "")
                fflush(stdoutSafe)
            } else {
                print("\n\(prefix) ...", terminator: "")
                fflush(stdoutSafe)
            }
        } else if progressPercent != prevProgressPercent {
            if let progressText {
                print("\r\(prefix) \(progressText)", terminator: "")
                fflush(stdoutSafe)
            } else {
                print("\r\(prefix)", terminator: "")
                fflush(stdoutSafe)
            }
        }
    }

    nonisolated func installerDidUpdate(toStage stage: String, progress: Double?) {
        updateTask.withValue { task in
            task = Task { [prev = task] in
                await prev?.value
                await _installerDidUpdate(toStage: stage, progress: progress)
            }
        }
    }

    nonisolated func currentStatus() -> StatusSnapshot {
        statusSnapshot.value
    }

    func confirmRevocation(of certificates: [DeveloperServicesCertificate]) async -> Bool {
        print("\nThe following certificates must be revoked:")
        print(
            certificates.map {
                "- \($0.attributes!.name!) (expires \($0.attributes!.expirationDate!.formatted(date: .abbreviated, time: .shortened)))"
            }.joined(separator: "\n")
        )
        do {
            return try await Console.confirm("Continue?")
        } catch {
            return false
        }
    }
}
