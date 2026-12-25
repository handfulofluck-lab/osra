import Foundation
import NetworkExtension
import OSRAMacAgentFilterProvider

/// The system extension's entry point (roadmap 5.9, step (iii), #988).
///
/// The system starts this process and expects it to hand control to Network Extension, which reads
/// `NEProviderClasses` from the Info.plist and creates the provider by name. Built by `MacAgent/project.yml`
/// (the `OSRAFilter` target): a Swift package cannot produce a system extension bundle.
///
/// The class is looked up by name only, so the first line names it in code. Without a reference the linker may
/// leave it out of the executable, and the system would then find no provider.
_ = NSStringFromClass(FilterDataProvider.self)

autoreleasepool {
    NEProvider.startSystemExtensionMode()
}
dispatchMain()
