import Foundation

/// The bundle that holds MMCHome's resources: the home screen's UI and the service registry.
enum HomeResources {
    /// SwiftPM's name for it: `<package>_<target>.bundle`.
    static let bundleName = "MacMediaCenter_MMCHome.bundle"

    /// In an app bundle, `Contents/Resources/<bundleName>`, where `scripts/build-app.sh` puts it and code signing
    /// allows it. Else SwiftPM's `Bundle.module`, which looks beside the executable, then in the build folder, and stops
    /// the program if it finds it in neither.
    static var bundle: Bundle {
        if let resources = Bundle.main.resourceURL,
            let bundle = Bundle(url: resources.appendingPathComponent(bundleName, isDirectory: true))
        {
            return bundle
        }
        return Bundle.module
    }
}
