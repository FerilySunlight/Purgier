import SwiftUI

/// Every file on the Mac in one live list, like Everything on Windows.
struct FileSearchView: View {
    let isVisible: Bool
    @EnvironmentObject private var store: PurgeStore
    @ObservedObject private var startup = StartupPreferenceStore.shared

    var body: some View {
        FileSearchPane(
            model: .shared,
            isVisible: isVisible,
            staysInBackground: startup.showsMenuBarIcon && startup.launchesAtLogin,
            onStayInBackground: {
                startup.setShowsMenuBarIcon(true)
                startup.setLaunchesAtLogin(true)
            },
            onLookDeeper: { store.isLookDeeperPresented = true }
        )
        // Access can be granted while the tab is open.
        .onChange(of: store.hasFullDiskAccess) { _ in FileSearchModel.shared.start() }
    }
}

struct FileSearchPane: View {
    @ObservedObject var model: FileSearchModel
    let isVisible: Bool
    let staysInBackground: Bool
    let onStayInBackground: () -> Void
    let onLookDeeper: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Spacing.small) {
            controls
                .padding(.horizontal, AppDetailPageLayout.horizontalInset)
            FileSearchTable(model: model, page: model.page, searchNumber: model.searchNumber)
                .overlay { emptyMessage }
                .overlay(alignment: .top) { Divider() }
            footer
                .padding(.horizontal, AppDetailPageLayout.horizontalInset)
                .padding(.bottom, AppStyle.Spacing.small)
        }
        .onAppear { model.setVisible(isVisible) }
        .onDisappear { model.setVisible(false) }
        .onChange(of: isVisible) { model.setVisible($0) }
    }

    private var controls: some View {
        HStack(spacing: AppStyle.Spacing.xSmall) {
            CapsuleSearchField(
                query: $model.text,
                prompt: "File name",
                accessibilityLabel: "Search all files",
                width: 300
            )
            Spacer(minLength: 0)
            Menu {
                Toggle("Match Case", isOn: $model.matchesCase)
                Toggle("Match Path", isOn: $model.matchesPath)
                Toggle("Regular Expression", isOn: $model.usesRegex)
                Divider()
                Toggle("Hide Future Dates", isOn: $model.hidesFutureDates)
            } label: {
                FilterChip(style: .dropdown, label: String(localized: "Search options"))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    @ViewBuilder
    private var emptyMessage: some View {
        if model.page.files.isEmpty {
            Group {
                if model.page.isInvalidPattern {
                    Text("This regular expression isn't valid")
                } else if !model.isReadingDisk {
                    Text("No files found")
                }
            }
            .font(AppStyle.Typography.body)
            .foregroundStyle(AppColors.textSecondary)
        }
    }

    private var footer: some View {
        HStack(spacing: AppStyle.Spacing.small) {
            if model.isReadingDisk { ProgressView().controlSize(.small) }
            Text(String(localized: "\(model.page.total) items"))
                .font(AppStyle.Typography.metadata.numbers)
                .monospacedDigit()
                .foregroundStyle(AppColors.textSecondary)
            Spacer(minLength: 0)
            if model.access == .limited {
                Button("Show protected folders too", action: onLookDeeper)
                    .buttonStyle(.purge(.secondary))
                    .help("Without Full Disk Access, Desktop, Documents, Downloads, media folders and other drives are left out.")
            }
            if !staysInBackground {
                Button("Keep running in the background", action: onStayInBackground)
                    .buttonStyle(.purge(.secondary))
                    .help("Purgier stays in the menu bar and opens at login, so the list is always ready.")
            }
        }
    }
}
