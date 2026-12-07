import SwiftUI

@main
struct PictureBookApp: App {
    @State private var photos = PhotoLibraryService()
    @State private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(photos)
                .environment(store)
        }
    }
}

/// Shows onboarding until the user grants photo access, then the bookshelf.
struct RootView: View {
    @Environment(PhotoLibraryService.self) private var photos
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if photos.hasAccess {
                BookshelfView()
            } else {
                PermissionView()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // The user may have changed access in Settings while we were in the background.
            if phase == .active { photos.refreshAuthorization() }
        }
    }
}
