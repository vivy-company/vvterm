import SwiftUI

struct LockedDockerCard: View {
    static let wideLayoutMinimumWidth: CGFloat = 560

    let style: StatsVisualStyle
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            AppleCard(style: style) {
                ViewThatFits(in: .horizontal) {
                    wideLayout
                        .frame(minWidth: Self.wideLayoutMinimumWidth, alignment: .topLeading)
                    compactLayout
                }
                .padding(style.cardPadding)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .buttonStyle(StatsCardButtonStyle())
        .accessibilityLabel(Text("Unlock Docker monitoring"))
    }

    private var wideLayout: some View {
        HStack(alignment: .top, spacing: 26) {
            VStack(alignment: .leading, spacing: 14) {
                header

                Text(String(localized: "Inspect containers, catch unhealthy services, and control Docker without leaving your session."))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(style.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                unlockPill
            }
            .frame(maxWidth: 360, alignment: .leading)

            VStack(alignment: .leading, spacing: 13) {
                featureRows
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var compactLayout: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                header
                Spacer(minLength: 8)
                compactUnlockPill
            }

            Text(String(localized: "Inspect containers, catch unhealthy services, and control Docker."))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(style.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                featureRows
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 13) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.blue)
                    .frame(width: 46, height: 46)
                    .background(Color.blue.opacity(0.14), in: Circle())

                Image(systemName: "lock.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 17, height: 17)
                    .background(Color.blue, in: Circle())
                    .overlay {
                        Circle()
                            .stroke(style.cardFill, lineWidth: 2)
                    }
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(String(localized: "Docker"))
                        .font(.headline.weight(.bold))
                    ProBadge(compact: true)
                }
                .foregroundStyle(style.primaryText)

                Text(String(localized: "Pro monitoring"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.secondaryText)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var unlockPill: some View {
        HStack(spacing: 7) {
            Image(systemName: "lock.open")
                .font(.caption.weight(.bold))
            Text(String(localized: "Unlock Docker"))
                .font(.subheadline.weight(.bold))
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
        }
        .foregroundStyle(Color.blue)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.blue.opacity(0.12), in: Capsule())
    }

    private var compactUnlockPill: some View {
        ViewThatFits(in: .horizontal) {
            unlockPill
            HStack(spacing: 6) {
                Image(systemName: "lock.open")
                    .font(.caption.weight(.bold))
                Text(String(localized: "Unlock"))
                    .font(.subheadline.weight(.bold))
            }
            .foregroundStyle(Color.blue)
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color.blue.opacity(0.12), in: Capsule())
        }
    }

    @ViewBuilder
    private var featureRows: some View {
        LockedDockerFeature(
            systemImage: "list.bullet.rectangle",
            title: String(localized: "Containers"),
            subtitle: String(localized: "Search, sort, and inspect state"),
            color: .blue,
            style: style
        )
        LockedDockerFeature(
            systemImage: "waveform.path.ecg",
            title: String(localized: "Health"),
            subtitle: String(localized: "Spot unhealthy services fast"),
            color: .green,
            style: style
        )
        LockedDockerFeature(
            systemImage: "power",
            title: String(localized: "Actions"),
            subtitle: String(localized: "Start, stop, and restart"),
            color: .orange,
            style: style
        )
    }
}

private struct LockedDockerFeature: View {
    let systemImage: String
    let title: String
    let subtitle: String
    let color: Color
    let style: StatsVisualStyle

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.primaryText)
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(style.secondaryText)
            }

            Spacer(minLength: 0)
        }
        .lineLimit(1)
    }
}

struct DockerContainerCardRow: View {
    let container: DockerContainer
    let style: StatsVisualStyle

    var body: some View {
        HStack(spacing: 14) {
            Circle()
                .fill(dockerStatusColor(container))
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 3) {
                Text(container.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(container.image)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            ProcessBadge(
                title: String(localized: "CPU"),
                value: container.cpuPercent,
                color: .pink,
                style: style
            )

            ProcessBadge(
                title: String(localized: "MEM"),
                value: container.memoryPercent,
                color: .blue,
                style: style
            )
        }
    }
}
