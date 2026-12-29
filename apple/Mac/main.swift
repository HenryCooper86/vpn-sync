// Where the Mac's system extension starts: it waits until the system asks for a PacketTunnelProvider (named in Info.plist).
import Foundation
import NetworkExtension

autoreleasepool { NEProvider.startSystemExtensionMode() }
dispatchMain()
