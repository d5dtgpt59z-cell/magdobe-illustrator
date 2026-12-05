# Magdobe Illustrator

<img src="Resources/AppIcon/Magdobe-Icon.png" alt="Magdobe Illustrator app icon" width="112">

[![macOS tests](https://github.com/d5dtgpt59z-cell/magdobe-illustrator/actions/workflows/macos.yml/badge.svg)](https://github.com/d5dtgpt59z-cell/magdobe-illustrator/actions/workflows/macos.yml)

A native macOS vector editor, built from scratch with SwiftUI, AppKit, and Core Graphics. Version 0.10.0 adds user-supplied CMYK ICC profiles and a checked production PDF/PDF-X-4 export pipeline to the printer-specification and PressCheck workflow. Choose your image provider and an optional Claude prompt assistant, using your own API keys or supported CLI sign-ins. Generated images become editable vector objects in a workspace with real groups and layers, brushes, native project saving, and SVG/PDF/PNG export. Magdobe source is open under the [MIT license](LICENSE); the separate [PressCheck worker](https://github.com/d5dtgpt59z-cell/presscheck) and its renderer/production converter are supplied under their AGPL terms, with source and notices in the release. The native editor is original code and does not depend on Adobe applications or proprietary Adobe libraries.

## Open the app

**[Download Magdobe Illustrator 0.10.0 for Apple Silicon (.dmg)](https://github.com/d5dtgpt59z-cell/magdobe-illustrator/releases/download/v0.10.0/Magdobe-Illustrator-0.10.0-arm64.dmg)** · [Release notes](https://github.com/d5dtgpt59z-cell/magdobe-illustrator/releases/tag/v0.10.0) · [SHA-256 checksum](https://github.com/d5dtgpt59z-cell/magdobe-illustrator/releases/download/v0.10.0/Magdobe-Illustrator-0.10.0-arm64.dmg.sha256)

Open the disk image, drag **Magdobe Illustrator** into **Applications**, then launch the installed app. Both the app and DMG are Developer ID-signed, Apple-notarized and stapled; Gatekeeper assessment passed. The installer is **arm64 only**, with a **macOS 14+ deployment target**, and was tested on **macOS 26.5.2**. A fresh quarantined installation on another Mac and actual macOS 14 runtime compatibility remain unverified; an Intel installer is not included. Apple distribution validation does not establish independent PDF/X certification, Adobe Illustrator compatibility or supplier approval.

A packaged application requires macOS 14+ and a Mac matching the package's architecture. Its artwork helper and vector-conversion runtime travel inside the app: users do not need to install Python, Homebrew or Xcode. On launch, choose **New Document** or open an existing `.mvector` project.

AI providers are optional for manual drawing, local image vectorization and export. API connections need your own provider account/key and internet access. Choose a service in **Settings → AI Providers**. Codex and Claude Code are optional connections requiring their respective installed, signed-in CLIs; API connections do not require those CLIs.

## Build from source

Developer requirements: macOS 14+, Xcode with a Swift 6 toolchain, and Python 3.9–3.14 with `venv`/`pip` (3.11 recommended). The first development build downloads the two pinned vector-conversion packages.

```sh
git clone https://github.com/d5dtgpt59z-cell/magdobe-illustrator.git
cd magdobe-illustrator
```

Build and launch from this directory:

```sh
./script/build_and_run.sh
```

The script builds an optimized development app at `dist/Magdobe Illustrator.app`, signs it for local use, and launches it. `--debug` builds with debugging enabled. Pass `--build-only` to update the bundle without restarting an active document session. It uses installed Xcode when available without changing the system developer-tool selection. The native editor has no third-party Swift package dependencies. The build script installs a local Python environment with VTracer 0.6.15 and svgpathtools 1.8.0 for vector conversion. The project-local Codex Run action calls this script.

For a new runtime, set `MAGDOBE_PYTHON=python3.11` before building if the default `python3` is too new. Existing supported runtimes are reused. Setup rejects Python 3.15+, which crashed the pinned tracer in CI; CI uses Python 3.11.

## Build a portable Mac app

Release builders need Xcode with Swift 6 and its command-line tools, plus Node/npm to compile the bundled production console. The project builds with Swift Package Manager; no Xcode project or IDE session is needed. The build script downloads a pinned, checksum-verified standalone Python 3.11 runtime and prepares its build environment; a separate Homebrew or global Python 3.11 installation is not required. From the repository root:

```sh
./script/build_release.sh
```

This prepares `dist/release/Magdobe Illustrator.app` with bundled artwork and PressCheck workers, Python runtimes, vector-conversion dependencies, a static local production console, HTTPS certificate roots, source archives and third-party notices. The exact PressCheck revision is pinned in `script/presscheck-source.json`; a clean matching checkout can be supplied with `MAGDOBE_PRESSCHECK_SOURCE`. Build dependencies are pinned in `script/release-requirements.txt`, with standalone runtime/source checksums recorded in the release locks. Each build targets one architecture, `arm64` or `x86_64`, matching its Python runtime. Set `MAGDOBE_RELEASE_DIR` for a new versioned destination. The script keeps the development app separate and refuses to overwrite an existing release app. Recipients need none of these build tools.

These source-build commands produce an ad-hoc-signed preview for local validation, separately from the signed public installer linked above. Follow [Mac distribution](docs/macos-distribution.md) for the explicit signing, notarization, stapling, verification and packaging steps using your own signing identity and notarytool Keychain profile. These steps do not publish anything automatically.

## Save and export

On the canvas, click **Save Project** or press **Command-S** to save an editable `.mvector` document. The toolbar's **Export** menu and **File → Export** offer **SVG**, **PDF**, and **PNG** in the same panel.

In **Draw with AI**, a finished preview has its own **Save Project…** button and **Export** menu. Save the generated artwork directly without inserting it into the canvas. The preview panel offers **Editable Project / SVG / PDF / PNG** with an explanation of each format. Saving the preview does not save or replace the canvas document.

Exports and preview project saves run in the background, write atomically, and show success or an actionable error. After saving, choose **Open in Magdobe**, **Open in Safari**, or **Open in Preview**, depending on the format, or **Show in Finder**. Existing SVG options are retained. Dense artwork now uses cached paths, a responsive navigation preview, and background viewport rendering; exports always retain the original vectors. See [save/export behavior and validation](docs/save-and-export.md).

## Prepare artwork for production

**File → Check and Save a Print PDF…** records your own printer's physical dimensions, bleed, safe inset, minimum text/stroke/raster limits and specification reference. Save reusable local printer profiles. An optional assistant uses your selected provider or supported Codex/Claude account connection to propose settings from the supplied instructions. Every proposal requires review; missing tolerances stay unknown. Fit or crop a separate delivery copy without stretching or rewriting the source geometry.

**Save Editable Print SVG…** preserves editable paths, IDs, groups and roles at explicit millimetre dimensions. **Check File** runs the bundled PressCheck engine and opens its source-preserving report. **File → Open Print Workspace in Browser…** opens a token-protected loopback console with card preflight and a parametric straight-tuck carton study. Download its cut, crease, glue and reference layers as a native editable `.mvector` project or SVG.

**File → Export → Print PDF…** opens the physical setup. Import the CMYK ICC profile supplied by your printer, enter the output condition and select CMYK PDF or PDF/X-4, rendering intent and black point compensation. Magdobe prepares vector geometry and outlines text in a separate draft. The bundled Ghostscript engine performs ICC conversion once; a separate qpdf-based audit checks the written output before it replaces the destination. The report records the exact profile hash, page boxes, color spaces and inspection limits. ICC bytes travel with the editable project; AI requests and SVG job metadata contain only its name and hash.

SVG remains RGB. PDF paint operations can be reconstructed or clipped by the production converter; the editable project and SVG retain their object identities and layers. Spot separations, K-only black overrides, ink-limit verification, tooling approval and physical fit are not provided. Supported PDF checks are not full independent ISO conformance certification or supplier approval. See [production PDF workflow and limits](docs/production-pdf.md).

## Design packaging in Nadeaumatic

Open **Nadeaumatic** in a new document to import a protected dieline, generate four editable designs, revise them through conversation, compare SKU versions, and preview supported cartons as they fold. The workspace brings together PressCheck, full-scale proofs, printer-profile export, and barcode and QR decoding. [Nadeaumatic workflow and interoperability](docs/nadeau.md)

Choose **Quick Tour** inside Nadeaumatic to walk through the four steps and open a sample. For drawing, open **Help → Magdobe Quick Tour**. The **Print** workspace has its own tour for checking and saving a print PDF.

## Draw with AI

Click **Draw with AI** in the toolbar, or press **Shift-Command-G**. Describe your artwork, choose the image style, composition, and vector detail, then click **Generate Editable Artwork**. Compare **Editable vectors** with **Source image**, then **Add to Canvas**. Insertion is one undoable action; a blank document adopts the generated image size, while an existing document fits the new artwork inside its artboard.

Open **Providers…** in the drawing panel or **Magdobe Illustrator → Settings…** (**Command-Comma**) to choose a service. **Codex** is the default and uses the installed Codex CLI with your existing ChatGPT sign-in, without an API key. Other image options are **OpenAI**, **Google Gemini**, **OpenRouter**, and an **OpenAI-compatible** image API. Enter your provider's model, API base URL, and key, click **Save Connection**, then **Check Connection**. Authentication checks do not request a billed image; model access is checked when you generate.

An optional **Claude API** or **Claude Code** prompt assistant powers **Improve Prompt**. Review and edit its suggestion, then choose **Keep Original** or **Use This Prompt**. Claude refines the brief; your selected image provider generates the illustration.

API keys are stored in macOS Keychain for the provider and full API endpoint, separately from projects and saved profiles. A ChatGPT or Claude subscription does not automatically include API credits. Prompts and reference images go to the image provider you select; Magdobe never switches to another provider automatically. See [provider setup, security, and validation](docs/ai-providers.md).

**Vectorize an Existing Image** converts a PNG, JPEG, or WebP locally. This does not require an AI provider. Vectorization approximates shading with colored Bézier contours, simplifying fine texture and outlining text. **Detailed** is the default. **Ultra** preserves smaller accents and finer color transitions but can produce tens of thousands of objects and much larger files.

Choose a detail setting and **Rebuild Last Image** to retrace the last completed source without another image request. With a preview open, the button becomes **Rebuild These Vectors**. Use **Save Project…** or **Export → SVG…** in the preview to save the vectors directly, or insert them with **Add to Canvas**. Existing canvas edits stay unchanged; rebuilding creates new artwork from the source image. Exporting an older, simplified document alone will not add detail. See [vector detail, measurements, and limits](docs/vector-detail.md).

Source images, prompts, SVGs, vector previews, and native projects are retained in `~/Library/Application Support/Magdobe Illustrator/Artwork/`. Use **Show Source Files** to find a result. Packaged builds run the artwork helper inside the app. Development builds use the local Python environment under `~/Library/Application Support/Magdobe Illustrator/Runtime/`, referenced by their `runtime.json`. Optional Codex connections discover the installed CLI at runtime, so installing Codex later does not require rebuilding Magdobe.

The cream paper texture is the editor workspace. The white artboard and exported artwork retain their existing behavior. Custom editor and generation controls have native hover tooltips. The generated app icon is included in `Resources/AppIcon/`.

## Freehand drawing and brushes

Choose **Pencil (N)** for an editable centerline or **Brush (B)** for a filled vector outline. Drag on the artboard; release to add one object and one undo step. Escape cancels an unfinished stroke. Click without dragging to make a dot.

The brush inspector includes **Round**, **Tapered Ink**, and **Calligraphy** presets, a live preview, color, size, smoothing, opacity, and optional tablet pressure. Calligraphy adds nib angle and roundness. Use **[ / ]** on the canvas to change size. Mouse and trackpad strokes use steady width; tablet pressure can vary brush width. Pencil retains a uniform editable stroke width.

Settings apply to the **next** stroke. Completed brushes are ordinary filled Bézier paths: use **Direct Selection (A)** to edit their outlines, or the existing appearance and transform controls to recolor, adjust opacity, move and resize them. Pencil curves retain editable centerlines and stroke widths. Strokes respect the active layer, group isolation, hidden/locked containers, undo/redo, save/open, clipboard, and existing SVG/PDF/PNG export. No raster images or proprietary brush definitions are embedded in SVG.

See [brush behavior, validation and limits](docs/brushes.md). This is the first brush system, not Illustrator brush-library compatibility: custom art/scatter/pattern/bristle brushes, a vector eraser, automatic Blob Brush merging, and live reapplication of a preset to completed strokes are not included. Physical-tablet pressure still needs a hardware check.

## Editable SVG export

Use **File → Export → SVG…** or the existing Export toolbar menu. Options preserve named object groups, outline text, remove formatting whitespace, and keep the entire artboard or fit the drawing. Exports run in the background with progress, cancellation and atomic saving. All geometry retains full coordinate precision; hidden objects and stable IDs are kept. The 2,199-object sample and validation report are in `QA/SVG/` and [`docs/svg-export.md`](docs/svg-export.md). Illustrator is not installed here, so actual Illustrator compatibility has **not** been verified.

## Working features

- Rectangle, ellipse, pen, freehand Pencil, vector Brush, and text tools.
- Cubic Bézier pen: click corners, drag smooth handles, click the first anchor to close a path, or press Return to finish an open path.
- Compound paths preserve multiple contours and holes using nonzero winding. Inner contours support direct node editing and transform with their parent object.
- Direct selection: drag individual anchors and control handles. Convert rectangles and ellipses to editable paths through Object → Convert to Path.
- Selection, Shift multiselection, marquee selection, movement, corner resizing, and numeric position/size editing. Shift constrains shape proportions and movement.
- Fill and stroke colors, alpha, stroke weight, object opacity, and quick color swatches.
- Hierarchical groups and nested layers with names, disclosure controls, inherited visibility/locks, drag into containers, and Move to Layer context commands. Groups move/resize/align as units; double-click to edit inside and press Escape to exit. See [groups and layers](docs/groups-and-layers.md).
- Alignment to the artboard for one object, or to the selection bounds for multiple objects.
- Undo/redo, duplication, and native copy/cut/paste of vector objects between document windows. Copy also places SVG text on the clipboard. Standard text-field clipboard actions remain available.
- Native document windows with New/Open/Save/Save As and `.mvector` JSON project files.
- SVG, vector PDF, and transparent PNG export. Export clips artwork to the artboard.
- Scroll/hand pan, pinch zoom, fit, actual size, and a visual grid.

The canvas uses a white artboard as a viewing surface. Exports have no automatic white background; add a white rectangle if the artwork needs one. PNG exports at one pixel per document unit, capped at 64 million pixels. SVG keeps text editable; line wrapping and font metrics can vary in another viewer. PDF and PNG use the native canvas renderer.

## Keyboard

| Action | Key |
| --- | --- |
| Selection / direct selection | V / A |
| Pen / pencil / brush | P / N / B |
| Rectangle / ellipse / text / hand | M / L / T / H |
| Pencil / brush size | [ / ] while the canvas has focus |
| Cancel an unfinished freehand stroke | Escape |
| Temporary hand | Hold Space on the canvas |
| Finish pen path / deselect | Return / Escape |
| Move selection | Arrow keys; Shift for 10 units |
| Copy / cut / paste | Command-C / X / V |
| Duplicate | Command-D |
| Group / ungroup | Command-G / Option-Command-G |
| New layer | Shift-Command-N |
| Exit group isolation | Escape |
| Undo / redo | Command-Z / Shift-Command-Z |
| Select all / deselect | Command-A / Shift-Command-A |
| Convert to path | Shift-Command-O |
| Fit / actual size | Command-0 / Command-1 |
| Zoom | Pinch, or Option/Command-scroll |
| Draw with AI | Shift-Command-G |
| AI provider settings | Command-Comma |
| Save / new / open | Standard macOS File menu shortcuts |

Tool-letter shortcuts apply when the canvas has focus. Enter a numeric inspector value and press Return or leave the field to apply it.

## Verification

```sh
./script/test.sh
./script/build_and_run.sh --verify
```

For a portable release preview, inspect its bundle layout and dependencies without signing or launching it:

```sh
python3 script/release.py verify --app "dist/release/Magdobe Illustrator.app" --mode preview --json
```

Preview verification checks portability; the distribution guide documents the separate signed and notarized readiness checks.

The tests cover project round trips, curve conversion/resizing, hit testing, compound contours and holes, compatibility with earlier projects, SVG XML/escaping, PDF/transparent PNG output, document validation, undo/redo, locks, duplication, and discarded single-anchor pen paths, and generated-artwork insertion with artboard sizing, compound contours, ID remapping, and undo/redo. The test script selects installed Xcode because some Command Line Tools installations do not include XCTest.

A live Codex App Server check generated a sample illustration through the existing ChatGPT sign-in and converted it into 16 editable objects. The native drawing panel completed the user-entered Optimus Prime versus Garbage Pail Kids request and displayed a vector preview containing 2,199 editable objects with Add to Canvas enabled.

Native UI checks completed: drawing an ellipse; undo and redo; converting to a path; dragging an anchor; drawing a curved open pen path; inserting text; saving and reopening a three-object project; copying and pasting a vector object; undoing the paste; and exporting SVG. The drawing and exported SVG are in `QA/`.

The native suite covers all four save/export formats, editable project round trips, atomic failure/cancellation, and save success/error state. Python tests cover provider HTTP adapters and worker routing, transient credentials, restricted Claude CLI execution, image-generation responses, safety rejections, usage limits, interleaved protocol events, image data validation, retained image detail, source preservation, coordinate precision, and complexity errors; see [how to run them](docs/vector-detail.md#validation). Twelve brush tests cover native canvas mouse-down/drag/up, Escape/focus-loss cancellation, bounded long gestures, pressure and taper geometry, intersections/opacity, layer locks, one-step undo, save/open and editable SVG round trips.

Portable-runtime tests cover moving the app, bundled-helper preference, source-build fallback, discovering a newly installed Codex CLI, clear missing-runtime errors and isolation of external CLI processes from the frozen Python environment.

Provider UI validation completed a local fixture image API request through a temporary Keychain entry, producing 3,835 editable objects. A fixture Claude Messages response completed **Improve Prompt → Review Prompt → Use This Prompt**. Temporary test keys were removed. Keyed services were tested with offline and local fixtures, not live OpenAI/Gemini/OpenRouter/Anthropic credentials. The Claude Code CLI was not installed in the development environment, so its live sign-in and prompt-improvement flow remain unverified. The Codex connection was tested with both successful image generation and an actual provider safety rejection. See [the provider validation details](docs/ai-providers.md#validation).

Groups/layers tests also cover native outline selection, nested selection/isolation, group transforms, inherited visibility/locks, hierarchy validation, copy/paste, undo, and the actual 2,199-object illustration. The grouped illustration keeps every shape and renders identically to the flat original.

Distribution checks cover release gating and actual relocated frozen workers, including offline tracing, fixture image/text APIs, HTTPS certificate verification, 2,199-object preflight, CMYK/PDF/X-4 conversion and failure preservation, production console assets, structural handoff and saved-profile persistence. These tests run on the development Mac and do not replace a quarantined installation test on another Mac. See [Mac distribution and signing](docs/macos-distribution.md).

## Next development stages

1. Editing depth: rotate/reflect, node insertion/deletion, corner/smooth conversion, snapping, and rulers.
2. Vector operations: boolean operations, clipping masks, gradients, and richer stroke controls.
3. Interchange: SVG import with a deliberately supported feature set, placed images, and font controls/text outlines.
4. Professional documents: multiple artboards, calibrated soft proofing, ink/separation controls, further print preparation, performance profiling and broader interoperability testing.

Version 0.10.0 does not import SVG/AI files or offer Illustrator feature parity. Generated structural `.mvector` projects can be opened directly. The signed, notarized Apple Silicon installer is available in the [0.10.0 release](https://github.com/d5dtgpt59z-cell/magdobe-illustrator/releases/tag/v0.10.0).

## Source map

- `App/`: document scene, application activation, and commands.
- `Models/`: Codable vector geometry, color, validation, and native document format.
- `Stores/`: per-window tools, selection, appearance defaults, and undo transactions.
- `Canvas/`: small AppKit bridge for rendering and precise pointer/keyboard input.
- `Views/`: SwiftUI editor layout, tools, inspector, and layers.
- `Services/`: shared Core Graphics renderer and SVG/PDF/PNG serialization.

## Project status and assets

This is an early native editor with a [signed, notarized Apple Silicon download](https://github.com/d5dtgpt59z-cell/magdobe-illustrator/releases/tag/v0.10.0), development builds and a portable release-build workflow. General SVG import is not included. The application source is available under the [MIT license](LICENSE). Clone it, try it, break it, improve it. Make something.

The icon and illustration regression fixtures were generated during development; they are examples, not official brand or character artwork. Third-party names, characters and trademarks remain the property of their respective owners; the software license does not grant rights to those properties.
