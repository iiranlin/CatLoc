//
//  Constants.swift
//  LocalDevVPN
//
//  Created by Magesh K on 11/07/26.
//  Copyright © 2026 LocalDevVPN. All rights reserved.
//

import Foundation

struct TunnelConstants {
    static let ifaceIPConfigurationKey = "TunnelIfaceIP"
    static let peerIPConfigurationKey = "TunnelPeerIP"

    static let defaultIfaceIP = "10.7.1.1/32"
    static let defaultPeerIP = "10.7.0.1/32"
    static let defaultAllowIntermediateAddresses = true

    static let mitmEnabledKey = "WlocMitmEnabled"
    static let mitmTargetKey = "WlocTarget"
    static let mitmProxyPort: UInt16 = 19090
    static let mitmAdminPort: UInt16 = 19091
    static let mitmHosts = ["gs-loc.apple.com", "gs-loc-cn.apple.com"]
}
