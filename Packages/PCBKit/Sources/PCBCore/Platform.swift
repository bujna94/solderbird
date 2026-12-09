// The engine's Foundation, for every PCBKit module: the browser build uses
// FoundationEssentials, which leaves out the ICU locale data (tens of MB) that
// full Foundation brings and the engine doesn't need.
#if os(WASI)
@_exported import FoundationEssentials
@_exported import WASILibc
#else
@_exported import Foundation
#endif
