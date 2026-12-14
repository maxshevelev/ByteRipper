import HTTPTransport

// The one place that chooses: the manifest links the transport of the system
// being built for, and only that one can be imported.
#if canImport(HTTPTransportNetwork)
import HTTPTransportNetwork

typealias SystemTransport = NetworkTransport
#elseif canImport(HTTPTransportNIO)
import HTTPTransportNIO

typealias SystemTransport = NIOTransport
#endif
