import Foundation
import Merche

#if os(Linux)
exit(MainActor.assumeIsolated { LinuxApp.run() })
#else
print("The SwiftPM app target is for Linux. On macOS, build Merche.xcodeproj.")
exit(1)
#endif
