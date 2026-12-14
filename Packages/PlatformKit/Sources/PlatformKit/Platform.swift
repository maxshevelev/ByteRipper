@_exported import PlatformInterface

// The one place that chooses: the manifest links the target for the system
// being built for, and only that one can be imported.
#if canImport(PlatformApple)
import PlatformApple

public typealias Platform = ApplePlatform
#elseif canImport(PlatformLinux)
import PlatformLinux

public typealias Platform = LinuxPlatform
#endif
