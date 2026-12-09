# STEP Quick Look

A Quick Look extension for macOS built on STEPMesh. With it, Finder shows STEP files
(`.step`, `.stp`) as the models they hold:

- **Preview:** select a file and press Space to see it in 3D. Drag to turn it, pinch or scroll
  to come closer, double-click to go back to the first view. The size of the model is shown
  underneath.
- **Thumbnails:** Finder's icons and gallery show the model itself, seen from the front, from a
  little to the right and from above, on a clear background.

Materials are guessed from the colours the file gives, the way KiCad's library colours its
parts: light grey is tin, muted yellow is gold, near black is moulded epoxy.

## Build and install

Requires macOS 15 and Xcode 16 or newer.

1. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` and put your own team ID and
   bundle identifier prefix in it. Local.xcconfig is not in git.
2. Open `STEPQuickLook.xcodeproj`, choose the **STEPQuickLook** scheme and **Product › Archive**,
   or build it in Release from the command line:

   ```sh
   xcodebuild -project STEPQuickLook.xcodeproj -scheme STEPQuickLook -configuration Release \
     -derivedDataPath build -allowProvisioningUpdates build
   ```

3. Move `STEPQuickLook.app` to `/Applications` and open it once. That registers the extensions.
   If Finder still shows plain icons, check **System Settings › General › Login Items &
   Extensions › Quick Look**, or run `qlmanage -r` and reopen Finder.

Build in Release: STEPMesh is about thirty times slower unoptimised.

## How it is made

| Folder | What it holds |
|---|---|
| `App` | The host app. It only carries the extensions, says so, and opens STEP files in a window. It declares the `org.iso.step` type, since macOS knows none for STEP files. |
| `Preview` | The preview extension: a `QLPreviewingController` that shows `ModelPanel`. |
| `Thumbnail` | The thumbnail extension: a `QLThumbnailProvider` that draws with `Snapshot`. |
| `Shared` | Used by all three: `ModelScene` reads the file and centres, turns and scales it; `ModelView` shows it with RealityKit; `Snapshot` draws it off screen with `RealityRenderer`; `Look` holds materials, light and camera. |

STEP files have Z up and RealityKit has Y up, so the model is turned on the way in. The light is
a small studio drawn in code as an equirectangular picture, for metal to reflect, and a key light
from above that casts shadows inside the model.

To check thumbnails from the command line, ask `QLThumbnailGenerator`, as Finder does;
`qlmanage -t` does not reach thumbnail extensions on current macOS.

## Licence

MIT, like STEPMesh.
