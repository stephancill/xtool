//
//  AppInstaller.swift
//  XKit
//
//  Created by Kabir Oberai on 13/11/19.
//  Copyright © 2019 Kabir Oberai. All rights reserved.
//

import Foundation
import SwiftyMobileDevice
import ConcurrencyExtras

public actor AppInstaller {

    public enum Error: LocalizedError {
        case userCancelled
        case invalidURL

        public var errorDescription: String? {
            switch self {
            case .userCancelled:
                return NSLocalizedString(
                    "app_installer.error.user_cancelled",
                    value: "The user cancelled the operation",
                    comment: ""
                )
            case .invalidURL:
                return NSLocalizedString(
                    "app_installer.error.invalid_url",
                    value: "Invalid URL",
                    comment: ""
                )
            }
        }
    }

    public enum Stage: Sendable {
        case connecting(Double)
        case uploading(Double)
        case installing(String, Double?)

        public var displayName: String {
            switch self {
            case .connecting:
                return NSLocalizedString(
                    "app_installer.stage.connecting",
                    value: "Connecting",
                    comment: ""
                )
            case .uploading:
                // installing is a better name although this is
                // technically uploading
                return NSLocalizedString(
                    "app_installer.stage.installing",
                    value: "Installing",
                    comment: ""
                )
            case .installing:
                return NSLocalizedString(
                    "app_installer.stage.verifying",
                    value: "Verifying",
                    comment: ""
                )
            }
        }

        public var displayProgress: Double {
            switch self {
            case .connecting(let progress):
                return progress
            case .uploading(let progress):
                return progress
            case .installing(_, let progress):
                return progress ?? 0
            }
        }
    }

    public let ipa: URL
    public let udid: String
    public let connectionPreferences: Connection.Preferences
    public init(
        ipa: URL,
        udid: String,
        connectionPreferences: Connection.Preferences
    ) {
        self.ipa = ipa
        self.udid = udid
        self.connectionPreferences = connectionPreferences
    }

    // synchronous
    public func install(
        timeout: TimeInterval? = nil,
        progress: @escaping @Sendable (Stage) -> Void
    ) async throws {
        let connection = try await Connection.connection(
            forUDID: udid,
            preferences: connectionPreferences
        ) {
            progress(.connecting($0 * 4/6))
        }

        try Task.checkCancellation()

        let uploader = try await IPAUploader(connection: connection)
        progress(.connecting(5/6))

        try Task.checkCancellation()

        // we need to start the installer quickly because sometimes it fails if we do it after
        // uploading the ipa to the device
        let installer = try await IPAInstaller(connection: connection)
        progress(.connecting(6/6))

        try Task.checkCancellation()

        let uploaded = try await uploader.upload(app: ipa) { currentProgress in
            progress(.uploading(currentProgress))
        }
        defer { uploaded.delete() }

        progress(.installing("Upload complete", 0))

        try Task.checkCancellation()

        enum InstallResult {
            case installerFinished
            case assumedFinishedAfterVerification
        }

        enum InstallState {
            case running
            case finished
            case failed(Swift.Error)
        }

        let lastProgress = LockIsolated<Double>(0)
        let state = LockIsolated<InstallState>(.running)
        let installerTask = Task {
            do {
                try await installer.install(uploaded: uploaded) { currentProgress in
                    progress(.installing(currentProgress.details, currentProgress.progress))
                    if let progressValue = currentProgress.progress {
                        lastProgress.withValue { value in
                            value = max(value, progressValue)
                        }
                    }
                }
                state.withValue { $0 = .finished }
            } catch {
                state.withValue { $0 = .failed(error) }
            }
        }

        let start = Date()
        var highProgressSince: Date?
        var result: InstallResult?
        while true {
            try await Task.sleep(nanoseconds: 500_000_000)

            switch state.value {
            case .finished:
                result = .installerFinished
                break
            case .failed(let error):
                throw error
            case .running:
                break
            }

            if let timeout, timeout > 0, Date().timeIntervalSince(start) > timeout {
                installerTask.cancel()
                throw NSError(
                    domain: "AppInstaller",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Install timed out"]
                )
            }

            if lastProgress.value >= 0.9 {
                if highProgressSince == nil {
                    highProgressSince = Date()
                } else if Date().timeIntervalSince(highProgressSince!) >= 5 {
                    result = .assumedFinishedAfterVerification
                    break
                }
            } else {
                highProgressSince = nil
            }

            if result != nil {
                break
            }
        }

        if case .assumedFinishedAfterVerification = result {
            installerTask.cancel()
            progress(.installing("Complete", 1))
        }

        _ = connection
    }

}
