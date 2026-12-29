import Foundation

extension NewsStore {
    /// What was ticked while the notes were in Spanish: an item's id carries the start of its text, so
    /// translating them would have lost the ticks. FNV-1a of each old id, by version and position.
    static let spanishIDs: [String: [UInt64]] = [
        "v59": [0x1c6ac88f35ec9cd1],
        "v58": [0x1822e4e786b008db, 0xfce26d1ee9db9f2d],
        "v57": [0x6dd711868d31fd49],
        "v56": [0xc59bdcc12b89ff2d],
        "v55": [0x9ff900eab564dd4a, 0x7deea972f738298, 0x7f5d3d86c812e9b1, 0xbc58494d39134f63],
        "v54": [0x8427a3ef33ae2507, 0x3996aad213b259fe, 0x97a6e1eb8e573b8c, 0xf501afae876696bf],
        "v53": [0xa663a8a073294cf, 0xfbef0c2e19e0049d, 0x7e4ab05c9450582a],
        "v52": [0x173c5d7537225cd3, 0x93ab3531c7757ba7, 0xc8d2c35f6db45f6a, 0xaebcf5cf872b3ddc, 0xa6068d7f995e68be, 0xf1546f3421fdfd9b],
        "v51": [0xe550eec6e7a7aa0e, 0x7dbc419aea220749, 0xc9bed7334c4aaf42],
        "v50": [0xf56bb418b673755b],
        "v49": [0x5f197d69e0ef8baa, 0xa17d0c6623012562, 0x344bdf4460b61053, 0x6120ca305c18e9c4, 0x508dc5a812b7a96d],
        "v48": [0x94e821ee9e1fe0d1, 0x2d895d8413296109, 0x22e9da22cf735981, 0x18f6b903ee6aaf51, 0x4d1b759a3662cc76, 0x7660dcbdd5a44735],
        "v47": [0x6c4703db0ccbf031],
        "v46": [0xd1ef47f0edf5b854, 0x187822aa4ffd0742, 0xf90f6e68681df8db],
        "v45": [0x643c1fb1e28d5ec0, 0x738fab4850bac7f8, 0xecc488d1d43a75a5, 0x8a2eab9951cebd73, 0xb9e010d49beec872, 0x965752b7fd3321e7, 0xcb4fd0cbd53563eb, 0x492e30b100868d23, 0x15bf41c85d39f5cc, 0x89015ff9933ea366, 0x65b5b5bb196be55e, 0x173f2299a285b20a],
        "v44": [0xe75d956d8aaa893c, 0x54661610ce89cfc8],
        "v43": [0x8bc1d68af89a6603, 0x35993110db8bc5c7, 0x34b7bee92ab7e88e],
        "v41": [0xe6449469f86e8791, 0xa9d39d1bf26b3047, 0x1cc7a49af1ea18bb],
        "v40": [0xb4bc8827652c51d, 0x701f94cee775ff8f, 0x5e111dab4d53dfe4, 0xa73dc2ee06ae990c, 0x366e4e45690b641d],
        "v39": [0xfeafc1894a577dd7, 0x8aab04bf8e18c32e, 0x93b9a440a759285a, 0x35e21394b53bebfd],
        "v38": [0x3f3508083b63269d, 0x85a9a16d0d75d759],
        "v37": [0xa1e18344077dd24d, 0x993a46ea43aec7a, 0xb0d5b8a61f8726c3, 0x4e2469f55886a234],
        "v36": [0x5b3d0bf211833590, 0x8b0a482571ae73bc],
        "0.9.8": [0xe35e6d3abf5436d1, 0x616aa687a87b0a2a, 0xc929eb6e64cfde5e, 0xe8218d6cdf71b10a],
        "0.9.7": [0x25c5e948c8727647, 0x14d6d37e5a358388, 0xd9a1ce0714e22e9b],
        "0.9.6": [0x7d47197048dd6bb1, 0xb4ebb820c352c63b],
        "0.9.5": [0x8c3d8354ff36cf16, 0xee426265347b5a18, 0xd49c39896205e3ee, 0xa1f8ea15af5b9587],
        "0.9.4": [0x5bac1111c1f96e91],
        "0.9.3": [0x368f783862a2d38d, 0xc0f7b13e4aad927c],
        "0.9.1": [0x6daf882d703717f4, 0x6c0575f6f329a6ae, 0x648fce93d8dc6a95],
        "0.9": [0x6394d320628a262f, 0xa7754aea13aca877, 0x6c8e065527348ff8],
        "0.8.6": [0x9b82c617fa790d53, 0xfb0c092073ff9124, 0xe782905fb52806e3, 0x9194982b934efe42, 0x19b27b94d34331d8, 0x7ccf6cd32ac997f7],
        "0.8.5": [0x182ef661302de103],
        "0.8.4": [0xd731e548f1e02f96, 0xd3858ece6711e0bb, 0xd5e951315d0c50ae],
        "0.8.2": [0x5f8d46806e87965c, 0xef032473ab4ef8c1, 0xa35a69827ad4c878, 0xbaba3ca5869fd55f, 0xb6dd9153d0a44235],
        "0.8": [0xd22ef4b272032ff3, 0xd53736b789e04ab, 0x2e899d83067998bf, 0x9d47b93e2fb27e85],
        "0.7.2": [0xf58b4c899be5b111, 0xe01d72474294d168, 0x20d171dbb9b1fe36, 0x282c8a77875692d2],
        "0.7.1": [0x71312bd718e88c40, 0x6ab4869c78168a6e],
        "0.7": [0xf37968761aaa7447, 0xda16b3e17c58dfc0, 0x8e9ae29405111a6, 0xc77ef1e69d573fda, 0xd86d7290813b57ca, 0x962392ea52e856ee],
        "0.6": [0xb69e44d2f1e65eff, 0x55dd4a6ca65a107e, 0xcd62006135332bc],
        "0.5": [0xae43d1e3dd79fec9, 0xae1d9721e462a3f6, 0x934ef3741d16e1c5, 0x2a4dc191ab9d5670],
        "0.4": [0xbe6d19ebb62189ef, 0x1152302a1d55e6e1, 0x655e5780691c2916, 0xf1c8f3fe6458f431, 0x1c15bb70cfc93d5e],
        "0.3": [0xd3ca74d832ab4621],
        "0.2": [0x4d678b80a28a8074, 0xde2fac6d89b88947, 0x8cdb23d32efd7e4a, 0x1b79bfb53641801b],
        "0.1": [0x9a6dfb10bfe1a393, 0xb23ec3018e78922, 0xe877f575cc946446, 0xdf006209b673a6cc],
    ]

    static func fnv(_ s: String) -> UInt64 { s.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } }

    /// The ticks of `old`, on the English items.
    static func migrate(_ old: Set<String>, to versions: [Version]) -> Set<String> {
        let hashes = Set(old.map(fnv))
        var out = old
        for v in versions {
            for (h, item) in zip(spanishIDs[v.id] ?? [], v.items) where hashes.contains(h) { out.insert(item.id) }
        }
        return out
    }
}
