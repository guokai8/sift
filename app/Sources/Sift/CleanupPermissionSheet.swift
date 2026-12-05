import SwiftUI

/// The sheet that asks for the permission to clean a drive.
///
/// The user pressed the button that moves the duplicates to the Trash,
/// and the drive the duplicates are on is not allowed for cleaning yet.
/// The sheet asks for the permission right there, so that the user does
/// not have to find the switch in the sidebar and come back.
///
/// The permission is for the drive, and not for this one move. A drive
/// that is allowed once is allowed until the user says otherwise, and
/// the setting in the preferences says whether that is remembered
/// across launches.
struct CleanupPermissionSheet: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Allow Cleanup on This Drive?")
                    .font(.system(size: Design.sheetTitleSize, weight: .semibold))
                Spacer()
            }
            .padding(12)

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                Text("Sift moves duplicates to the Trash, where they can be put back. A drive has to be allowed before anything on it is moved.")
                    .font(.system(size: Design.bodySize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(model.volumesNeedingPermission) { volume in
                    HStack(spacing: 8) {
                        Image(systemName: volume.symbol)
                            .frame(width: 18)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(volume.name)
                            Text(volume.mount)
                                .font(.system(size: Design.smallSize))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Text("Every file is checked again before it is moved, and the keeper of each group stays where it is.")
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            HStack {
                Spacer()
                Button("Not Now") {
                    model.declineCleanupPermission()
                }
                .keyboardShortcut(.cancelAction)

                Button("Allow and Continue") {
                    Task { await model.grantCleanupPermission() }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 420, minHeight: 260)
    }
}
