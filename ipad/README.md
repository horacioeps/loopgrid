# LoopGrid Pad (iPad) and LoopGrid Phone (iPhone)

Two apps from the same project. Each one can be a controller for LoopGrid on the Mac, over USB or Wi-Fi, or play by itself with sessions copied from the Mac or the hub.

You need Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and iOS 18 or later.

```bash
cd ipad
xcodegen generate
open LoopGridPad.xcodeproj
```

Choose your team in *Signing & Capabilities*, change the bundle identifier if Xcode asks for it, and run `LoopGridPad` or `LoopGridPhone`.
