import LoopGridRemote
import UIKit

/// La misma app corre en el iPad (LoopGrid Pad) y en el iPhone (LoopGrid Phone).
/// Los textos que nombran el aparato salen de aquí.
enum Device {
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
    /// "iPhone" o "iPad", para los textos.
    static let name = isPhone ? "iPhone" : "iPad"
    static let appName = isPhone ? "LoopGrid Phone" : "LoopGrid Pad"
    /// Cómo se presenta al Mac: aparato, app con su versión y sistema (página CONEXIONES).
    static func hello(mode: String = "control") -> RemoteHello {
        var u = utsname()
        uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return RemoteHello(role: "pad", name: UIDevice.current.name, mode: mode, app: "\(appName) \(BuildInfo.version)",
                           system: "\(isPhone ? "iOS" : "iPadOS") \(UIDevice.current.systemVersion)", model: model)
    }
    /// Icono del modo Autónomo.
    static let symbol = isPhone ? "iphone.landscape" : "ipad.landscape"
}
