# 3576: swift-protobuf is pinned at the newest release, with a floor of 1.37.0

`daemon/Package.resolved` pins swift-protobuf 1.44.0, but `daemon/Package.swift` asks only for
`from: "1.37.0"`, and the floor must not follow the pin.

Releases from 1.40.0 need Swift tools 6.2, and 1.38.0 and 1.39.0 need 6.1. The Linux builds use
Swift 6.0 and the Windows builds 6.1, where SwiftPM sets the pin aside and resolves the newest
release the toolchain can read: 1.37.0 on Linux, 1.39.0 on Windows. A floor of 1.44.0 would leave
both with nothing to resolve.

The generated `star.pb.swift` comes from the 1.44.0 generator. It is plain Swift that the older
runtimes also compile.

Raise the floor when the Linux and Windows workflows move to Swift 6.2.
