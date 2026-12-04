# NADEAU Packaging Studio

Open **NADEAU** in a new Magdobe Illustrator document. Each packaging project contains the imported dieline, its structural review, design alternatives, SKU versions, approved copy, reference images, and production settings. Use **Save Editable Project…** or Magdobe’s regular Save command to keep these in a `.mvector` file.

## Import and review the dieline

1. In **Dieline**, choose an SVG, vector PDF, or an Illustrator `.ai` saved with a PDF rendition. Set the page first for a multi-page PDF or AI file. **Save Original…** retrieves the original bytes, including other pages and Illustrator private data.
2. Review the layer and path roles. NADEAU reads recognized structural names from SVG and named PDF layers or inks, along with source trim and bleed boxes when supplied. It leaves ambiguous paths unresolved for review. Assign cut, fold or crease, glue, perforation, bleed, registration, or reference roles. These changes update the classification while the path geometry stays locked.
3. Compare the displayed trim and scale with the source dieline before confirming structural review. Record supplier approval separately in Production Setup. The geometry in imported PDF and AI files comes from the PDF rendition’s supported vector paths. Unsupported appearances, text, images, and native Illustrator editing data remain in the original. SVG import can independently inspect sanitized geometry with Inkscape when available on your Mac. See **Import notes** for the status of that inspection and for source features NADEAU could not represent.

## Designs, revisions, and SKUs

In **Designs**, supply the exact printed product name, a creative brief, and optional image references. **Generate Four Designs** creates four editable layers with independent layout, color, type, and vector artwork. Choose a text model using an existing Magdobe connection, or use the installed, signed-in Codex account. The provider receives the brief and reference cues. Magdobe adds the printed product name directly from your field and keeps the original dieline and approved-copy layers local. Claude Code uses reference color and aspect-ratio summaries. Codex and supported API text models can receive reference pixels.

Select a design and choose **Edit Selected on Canvas** to edit its typography and vector artwork in the existing Magdobe editor. **Import Magdobe Artwork** brings in visible editable artwork from a separate `.mvector` document. Fit it to the selected design face or align a full-wrap source artboard to the dieline. **Product Imagery** can place a supplied image or generate an unlettered asset with the selected image provider. Review generated imagery for likeness and markings before placing it. Placed imagery remains an independent image object that can be moved, resized, or replaced.

**Create Revision** uses the selected concept and conversation to add a new editable design. The revision regenerates the planned visual composition and carries placed images and code objects forward. Manual vector edits remain in the preceding design. Use **Duplicate as New SKU…** to copy the editable design and enter the new SKU and exact printed title. Place regulatory wording with **Add and Lock Approved Copy…**, for a named SKU or the entire family. NADEAU places the exact text you approve and keeps it locked during design work. Duplicating a SKU leaves the previous SKU’s barcode in its original design.

Select up to four designs for a side-by-side review. **Comparison PDF…** saves the selected flat proofs at a shared visual scale. For supported four-panel straight-tuck cartons that match the PressCheck geometry, **Fold** provides an interactive 3D proof with orbit, zoom and fold controls. The source cut and crease geometry drives the preview. Use a physical sample to check fit and closure.

## Preflight and deliverables

The **Production** tab has these controls after structural review and design selection.

- **Check with PressCheck** sends a physical-size SVG proof to the existing local checker and displays its findings. [Production setup and local checks](production-workflow.md)
- **Export Full-Scale RGB Proof PDF…** saves the active design at the reviewed physical scale, including its placed imagery. Closed glue areas stay unprinted. The original dieline remains the tooling reference.
- **Printer Profile and Production PDF/X…** opens Magdobe’s existing printer-ICC and Ghostscript workflow. The established PDF/X-4 exporter accepts vector artwork. For designs with placed imagery, save a CMYK PDF setup with the printer’s ICC profile, then choose **Export Checked CMYK PDF with Images…**. NADEAU verifies physical boxes, the profile, retained vector artwork and original image pixel dimensions. [Printer-profile production PDF export](production-pdf.md)
- **Check a PDF’s Dimensions and Color…** compares the PDF’s trim dimensions, bleed, used color spaces, and applicable output-intent profile to the job settings. A converter and a physical proof establish whether a file meets the printer’s production requirements.
- **Decode Selected Design** or **Decode Image or PDF…** reads barcode and QR payloads with ZXing-C++. Enter expected values, one per line, to check decoded contents. A calibrated verifier is required to obtain formal print-quality grades from printed samples.

## Interoperability verified

- Illustrator import was exercised with two Adobe-authored files from a public test corpus. `one.ai` was saved by Adobe Illustrator 24.1 as a PDF-compatible AI with a Zstandard private stream. `VectorApple.ai` was saved by Adobe Illustrator CS4 as PDF-compatible AI. NADEAU imported vectors from the PDF renditions and the source hashes matched afterward. Illustrator-native editing and round-trip verification require the Adobe application. [Illustrator parser test fixtures](https://github.com/opendesigndev/illustrator-parser-pdfcpu/tree/main/__tests__/fixtures)
- The signed-in Codex worker generated four distinct designs from a brief and a raster reference. A follow-up changed the selected motif while preserving its requested palette, layout, and typography. A separate live ImageGen call returned an unlettered product image, normalized and reviewed as an RGBA sRGB PNG.

Run `./script/test.sh` for the native suite. The [macOS workflow](../.github/workflows/macos.yml) runs the Python intake, design and production checks with the release runtime dependencies, including tests with decodable barcode and QR samples.
