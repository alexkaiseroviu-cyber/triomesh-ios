# TRIOMESH for iOS & iPadOS — App Store Connect Metadata Draft

- **App Name:** TRIOMESH
- **Subtitle:** Native 3D Mesh Modeling Studio
- **Bundle ID:** `com.triomesh.ios`
- **Primary Category:** Graphics & Design
- **Secondary Category:** Productivity
- **Age Rating:** 4+ (No objectionable content)
- **Price:** Free (or Paid — choose in App Store Connect)
- **Copyright:** © 2026 Alex Kaiser

## Promotional Text
Precision 3D mesh modeling on iPhone and iPad. Powered by Metal and a native C++17 geometry engine, with Apple Pencil sculpting, OBJ/USDZ exchange, and instant AR preview.

## Description
TRIOMESH is a native 3D modeling studio built for iPhone and iPadOS. Designed around a restrained Graphite Studio interface and a custom MetalKit renderer, TRIOMESH puts real topology editing, sculpting, materials, and industry-standard 3D exchange in a fast, offline-first workspace.

**Key Features**
- **Native C++17 Geometry Engine & Metal Viewport:** Smooth, event-driven Metal rendering with customizable studio lighting presets, reference ground grid, and wireframe overlay.
- **Full Object & Component Editing:** Pick and edit Objects, Faces, Edges, and Vertices. Extrude, inset, bevel, subdivide, smooth, inflate, and reposition vertices directly in the workspace.
- **Apple Pencil & iPadOS Ready:** Pressure- and altitude-aware sculpting, Apple Pencil double-tap to toggle sculpt mode, trackpad/mouse scroll zoom, pointer hover feedback, and full keyboard shortcuts (`⌘Z`, `⇧⌘Z`, `⌘O`, `⇧⌘S`, `⌘D`, `⌘R`, `⌘F`).
- **Open Standards & Files App Integration:** Save and open `.triomesh` projects directly from the Files app, import/export Wavefront OBJ and materials CSV, export Apple USDZ assets, and inspect your models in ARKit.
- **Private & Offline:** Zero tracking, zero telemetry, zero required accounts. All projects stay on your device.

## Keywords
3d modeling,mesh editor,cad,sculpt,metal,usdz,obj,apple pencil,ipad 3d,geometry,ar preview,3d studio

## App Privacy (App Store Connect)
- **Data Used to Track You:** None
- **Data Linked to You:** None
- **Data Not Linked to You:** None
- **Privacy Manifest:** Included (`PrivacyInfo.xcprivacy`), declaring `NSPrivacyAccessedAPICategoryFileTimestamp` (`C617.1`) for local project and asset catalog browsing.

## App Review Notes
- No account or login is required; the app launches directly into an interactive 3D studio scene.
- Camera access is optional and requested only when tapping **Project Actions -> Preview in AR** to place the current 3D mesh in ARKit.
- Local `.triomesh` and `.obj` files can be opened via the Files app or the in-app **Open Project…** / **Import OBJ…** menu items.
