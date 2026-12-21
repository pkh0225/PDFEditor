import AppKit

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let coordinator = DocumentCoordinator()
    application.delegate = coordinator
    withExtendedLifetime(coordinator) { application.run() }
}
