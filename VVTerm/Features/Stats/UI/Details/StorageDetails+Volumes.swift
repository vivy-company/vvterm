import CryptoKit
import Foundation
import SwiftUI

struct StorageVolumeSummaryRow: View {
    let volume: VolumeInfo
    let isHidden: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: volume.kind.systemImage)
                .font(.headline)
                .foregroundStyle(volume.kind.tint)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(volume.mountPoint)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if isHidden {
                        Image(systemName: "eye.slash")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Hidden from Stats"))
                    }
                }

                if !metadataTitle.isEmpty {
                    Text(metadataTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                ProgressView(value: min(max(volume.percent / 100, 0), 1))
                    .tint(volume.usageTint)
            }

            Spacer(minLength: 8)

            Text(formatUsedCapacity(volume.used, total: volume.total))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.vertical, 4)
    }

    private var metadataTitle: String {
        [volume.source, volume.fileSystem]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

struct StorageVolumeEmptyRow: View {
    let hasVolumes: Bool
    let isFiltered: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isFiltered ? "line.3.horizontal.decrease.circle" : "internaldrive")
                .font(.title3)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
    }

    private var title: String {
        if isFiltered { return String(localized: "No Matching Volumes") }
        return String(localized: "No Volumes")
    }

    private var message: String {
        if isFiltered, hasVolumes {
            return String(localized: "Clear the search to see all volumes.")
        }
        return String(localized: "No volumes reported")
    }
}

extension VolumeKind {
    var systemImage: String {
        switch self {
        case .physical:
            return "internaldrive"
        case .container:
            return "shippingbox"
        case .network:
            return "network"
        case .virtual:
            return "externaldrive.badge.questionmark"
        case .unknown:
            return "externaldrive"
        }
    }

    var tint: Color {
        switch self {
        case .physical:
            return .orange
        case .container:
            return .blue
        case .network:
            return .cyan
        case .virtual, .unknown:
            return .secondary
        }
    }
}

extension VolumeInfo {
    var usageTint: Color {
        if percent > 90 { return .red }
        if percent > 80 { return .orange }
        return .green
    }
}

func volumeAccessibilityIdentifier(_ volume: VolumeInfo, suffix: String) -> String {
    let identity: String
    switch volume.identity {
    case .stable(let platform, let fileSystemID, let mountPoint):
        identity = "stable|\(platform.rawValue)|\(fileSystemID)|\(mountPoint)"
    case .fallback(let platform, let source, let mountPoint, let fileSystem):
        identity = "fallback|\(platform.rawValue)|\(source)|\(mountPoint)|\(fileSystem)"
    }

    let token = SHA256.hash(data: Data(identity.utf8))
        .map { String(format: "%02x", $0) }
        .joined()
    return "vvterm.stats.storage.volume.\(token).\(suffix)"
}
