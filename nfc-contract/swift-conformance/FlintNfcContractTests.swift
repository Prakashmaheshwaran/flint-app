# Superseded — see `Tests/FlintNfcContractTests/FlintNfcContractTests.swift`

This standalone file was an early draft that imported a module that does not exist
(`FlintNfcContractHarness`) and could never have compiled.

The authoritative Swift harness is the SwiftPM package in this directory:

```
Package.swift
Sources/FlintNfcContract/Contract.swift
Tests/FlintNfcContractTests/FlintNfcContractTests.swift     ← 27 XCTest methods
RUN-ON-MAC.md                                               ← exact execution instructions
```

Run it with `swift test` from `swift-conformance/`. See `RUN-ON-MAC.md`.

**Status: NOT EXECUTED.** No Swift toolchain exists on the authoring host.
