import AppKit
import MMCMac

// Kept here: NSApplication holds its delegate weakly.
let delegate = MacApp()
let application = NSApplication.shared
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
