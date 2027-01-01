# TRIOMESH iOS — Release Status & Readiness Audit

**Version:** 1.0.0 (Build 1)  
**Bundle Identifier:** `com.triomesh.ios`  
**Deployment Target:** iOS 17.0 / iPadOS 17.0 (Universal: iPhone & iPad)  
**Last Updated:** January 1, 2027 (Phase 3 native geometry engine)

## Definition of "Finished" (Release-Ready State)

TRIOMESH iOS is considered release-ready when all of the following are implemented and verified on real Apple Xcode tooling:

1. **Core 3D Engine & Modeling**: Vendored C++17 engine (`engine/`) bridged via C ABI v2 with real primitive generation (Box, Sphere, Cone), topology edits (Extrude, Inset, Bevel, Subdivide, Edge Bevel, Vertex Move, Smooth, Inflate), pressure/altitude-aware sculpting, object & component picking (Object, Face, Edge, Vertex), transforms, materials (roughness/metallic/color), undo/redo history, and autosave.
2. **MetalKit 3D Viewport**: Custom Metal Blinn-Phong renderer (`Shaders.metal`, `MetalViewport.swift`), event-driven rendering (`enableSetNeedsDisplay`), full-vertex FNV-1a GPU buffer caching with automatic cache pruning, zero-drawable-size crash safety, grid/lighting presets/wireframe, orbit/pinch/double-tap, iPadOS scroll-wheel zoom, and Apple Pencil `UIPencilInteraction`.
3. **File & Format Exchange**: `triomesh-project` v1 save/load via Files app (`FileDocument` + `.onOpenURL` with security-scoped access), Wavefront OBJ/MTL import & export, USDZ export via ModelIO, project/asset catalogs, and ARKit Quick Preview.
4. **Apple Platform Polish & Compliance**:
   - Restrained Graphite Studio palette (obsidian, graphite, titanium, silver, white; zero purple or gold/amber tones).
   - Universal 1024x1024 `AppIcon` and `LaunchBackground` in `Assets.xcassets`, plus `AccentColor`.
   - Complete `Info.plist` including iPad 4-orientation multitasking support, Files app document types (`.triomesh` and `.obj`), camera usage description, and `ITSAppUsesNonExemptEncryption = false`.
   - Apple-required `PrivacyInfo.xcprivacy` privacy manifest (`NSPrivacyTracking = false`, `NSPrivacyAccessedAPICategoryFileTimestamp` with reason `C617.1`).
   - `Localizable.xcstrings` Xcode String Catalog for localization readiness.
   - iPadOS keyboard shortcuts (`⌘Z`, `⇧⌘Z`, `⌘O`, `⇧⌘S`, `⌘R`, `⌘F`, `⌘D`) and pointer `.hoverEffect(.highlight)`.
   - VoiceOver accessibility labels, values, hints, identifiers, and Dynamic Type bounds.
5. **Automated Verification on Apple Tooling**:
   - Native C++17 engine CMake build + CTest contract & mesh suite + `prek` pre-commit hooks.
   - `xcodebuild build` and `xcodebuild analyze` (Xcode Static Analyzer).
   - Real `TRIOMESHTests` XCTest unit tests on iPhone simulator.
   - Real `TRIOMESHUITests` XCUITest UI tests on both **iPhone** and **iPad** simulators with screenshot artifacts.
6. **Release Distribution Pipeline**:
   - `ExportOptions.plist` template, `.github/workflows/release.yml` archive/TestFlight workflow, and `docs/APP_STORE_METADATA.md`.

## Phase 3 — Native Geometry Engine & Modeling Core (branch: `feat/phase3-native-geometry-engine`)

Implemented on the feature branch (not yet merged to `main`):

- C++ engine owns authoritative editable geometry: persistent meshes with
  revisions, transactional edits, detailed validation, BVH picking,
  adjacency face groups, engine sculpting. C ABI v2 preserved additively.
- Swift workspace routes all modeling operations through the engine;
  `.triomesh` remains version 1 with byte-compatible snapshots.
- Native test suite expanded to 4 CTest suites (contract, mesh, geometry,
  C ABI) — all passing locally on Linux. New `Phase3EngineTests` XCTest
  suite added (10 tests). Branch CI run 53191828902 is fully green:
  native engine, iOS build + static analyzer + 39 unit tests, and
  XCUITest on both iPhone and iPad simulators with screenshot artifacts.
- CI and release workflows use `permissions: write-all`, restored to follow the repository owner's requirement; Dependabot PR #8
  (`upload-artifact` v7) merged (`afe73ad`) and PR #6
  (`setup-python` v7) merged (`45a6d31`) after rebase + green CI.
- Performance measurements: see `docs/PHASE3_PERFORMANCE.md` (measured
  numbers only; Swift harness could not run in the ARM64 sandbox).

See `docs/PHASE3_IMPLEMENTATION_REPORT.md` and `docs/PHASE3_AUDIT.md`
for the full account, including remaining limitations. Branch CI is
green; PR #9 merges to `main` after a final verification run.

## What Remains Blocked on Apple Developer Credentials

Everything that can be built and verified without an Apple Developer account is complete. To sign for physical devices, TestFlight, and the App Store, provide the following GitHub Actions secrets in `alexkaiseroviu-cyber/triomesh-ios`:

| Secret Name | Purpose |
|---|---|
| `APPLE_TEAM_ID` | 10-character Apple Developer Team ID |
| `APPLE_DISTRIBUTION_CERTIFICATE_BASE64` | Base64-encoded `.p12` Apple Distribution signing certificate |
| `APPLE_DISTRIBUTION_CERTIFICATE_PASSWORD` | Password for the `.p12` certificate |
| `APPLE_PROVISIONING_PROFILE_BASE64` | Base64-encoded App Store distribution provisioning profile for `com.triomesh.ios` |
| `APP_STORE_CONNECT_API_KEY_ID` | App Store Connect API Key ID (for TestFlight upload) |
| `APP_STORE_CONNECT_ISSUER_ID` | App Store Connect Issuer ID (for TestFlight upload) |
| `APP_STORE_CONNECT_API_PRIVATE_KEY` | Contents of `AuthKey_<KEY_ID>.p8` |

Once configured, trigger **Actions -> Release Archive & TestFlight** (`workflow_dispatch`) to build the signed `.ipa` and optionally upload directly to TestFlight.
