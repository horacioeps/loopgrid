import LoopGridRemote
import UIKit

/// The same app runs on the iPad (LoopGrid Pad) and on the iPhone (LoopGrid Phone).
/// Texts that name the device come from here.
enum Device {
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
    /// "iPhone" or "iPad", for the texts.
    static let name = isPhone ? "iPhone" : "iPad"
    static let appName = isPhone ? "LoopGrid Phone" : "LoopGrid Pad"
    /// How it introduces itself to the Mac: device, app with its version and system (CONNECTIONS page).
    static func hello(mode: String = "control") -> RemoteHello {
        var u = utsname()
        uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return RemoteHello(role: "pad", name: UIDevice.current.name, mode: mode, app: "\(appName) \(BuildInfo.version)",
                           system: "\(isPhone ? "iOS" : "iPadOS") \(UIDevice.current.systemVersion)", model: model)
    }
    /// Standalone mode icon.
    static let symbol = isPhone ? "iphone.landscape" : "ipad.landscape"
}
