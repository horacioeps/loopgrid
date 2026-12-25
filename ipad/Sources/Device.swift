import UIKit

/// La misma app corre en el iPad (LoopGrid Pad) y en el iPhone (LoopGrid Phone).
/// Los textos que nombran el aparato salen de aquí.
enum Device {
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
    /// "iPhone" o "iPad", para los textos.
    static let name = isPhone ? "iPhone" : "iPad"
    static let appName = isPhone ? "LoopGrid Phone" : "LoopGrid Pad"
    /// Icono del modo Autónomo.
    static let symbol = isPhone ? "iphone.landscape" : "ipad.landscape"
}
