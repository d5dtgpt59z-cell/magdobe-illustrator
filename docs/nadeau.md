# Nadeaumatic Packaging Studio

Open **Nadeaumatic** in a new Magdobe Illustrator document. Each packaging project contains the imported dieline, its structural review, design alternatives, SKU versions, approved copy, reference images, and production settings. Use **Save project…** or Magdobe’s regular Save command to keep these in a `.mvector` file.

Choose **Try a sample box** to open a folded carton with two editable designs. It works offline and uses sample dimensions.

## Import and review the dieline

1. Choose **Open a box template…** for an SVG, vector PDF, or an Illustrator `.ai` saved with a PDF rendition. Use **Open a different page** to set the page first for a multi-page PDF or AI file. **Save Original…** retrieves the original bytes, including other pages and Illustrator private data.
2. Review the layer and path roles. Nadeaumatic reads recognized structural names from SVG and named PDF layers or inks, along with source trim and bleed boxes when supplied. It leaves ambiguous paths unresolved for review. Assign cut, fold or crease, glue, perforation, bleed, registration, or reference roles. These changes update the classification while the path geometry stays locked.
3. Compare the displayed trim and scale with the source dieline before choosing **Confirm box and continue**. Record supplier approval separately in Production Setup. The geometry in imported PDF and AI files comes from the PDF rendition’s supported vector paths. Unsupported appearances, text, images, and native Illustrator editing data remain in the original. SVG import can independently inspect sanitized geometry with Inkscape when available on your Mac. See **Box details** for the status of that inspection and for source features Nadeaumatic could not represent.

## Designs, revisions, and SKUs

In **Art**, choose **Make art with AI** and supply the exact printed product name, a creative brief, and optional image references. **Make 4 designs** creates four editable layers with independent layout, color, type, and vector artwork. Choose a text model using an existing Magdobe connection, or use the installed, signed-in Codex account. The provider receives the brief and reference cues. Magdobe adds the printed product name directly from your field and keeps the original dieline and approved-copy layers local. Claude Code uses reference color and aspect-ratio summaries. Codex and supported API text models can receive reference pixels.

Choose **Draw on the box** to start in the Magdobe editor, or use **Edit in Magdobe** to work on the selected design there. **Use my Magdobe artwork** can start the first design with visible editable artwork from a separate `.mvector` document. **Add Magdobe artwork** adds it to an existing design. Fit it to the selected design face or align a full-wrap source artboard to the dieline. **Add an image** can place a supplied image or generate an unlettered asset with the selected image provider. Review generated imagery for likeness and markings before placing it. Placed imagery remains an independent image object that can be moved, resized, or replaced.

**Make a new version** uses the selected concept and conversation to add a new editable design. The revision regenerates the planned visual composition and carries placed images and code objects forward. Manual vector edits remain in the preceding design. Use **Duplicate for a new SKU…** to copy the editable design and enter the new SKU and exact printed title. Place regulatory wording with **Add and lock approved text…**, for a named SKU or the entire family. Nadeaumatic places the exact text you approve and keeps it locked during design work. Duplicating a SKU leaves the previous SKU’s barcode in its original design.

Open **Versions and approved copy** to select up to four designs for a side-by-side review. **Save side-by-side PDF…** saves the selected flat proofs at a shared visual scale. For supported four-panel straight-tuck cartons that match the PressCheck geometry, **Fold** provides an interactive 3D proof with orbit, zoom and fold controls. The source cut and crease geometry drives the preview. Use a physical sample to check fit and closure.

## Preflight and deliverables

The **Save** tab has these controls after structural review and design selection.

- **Check file with PressCheck** sends a physical-size SVG proof to the existing local checker and displays its findings. [Production setup and local checks](production-workflow.md)
- **Save full-size proof PDF…** saves the active design at the reviewed physical scale, including its placed imagery. Closed glue areas stay unprinted. The original dieline remains the tooling reference.
- **Set up print PDF…** opens Magdobe’s existing printer-ICC and Ghostscript workflow. The established PDF/X-4 exporter accepts vector artwork. For designs with placed imagery, save a CMYK PDF setup with the printer’s ICC profile, then choose **Save print PDF with images…**. Nadeaumatic verifies physical boxes, the profile, retained vector artwork and original image pixel dimensions. [Printer-profile production PDF export](production-pdf.md)
- **Check a PDF’s size and color…** compares the PDF’s trim dimensions, bleed, used color spaces, and applicable output-intent profile to the job settings. A converter and a physical proof establish whether a file meets the printer’s production requirements.
- Under **More print tools**, **Read codes on this box** or **Read codes from a file…** reads barcode and QR payloads with ZXing-C++. Enter expected values, one per line, to check decoded contents. A calibrated verifier is required to obtain formal print-quality grades from printed samples.

## Interoperability verified

- Illustrator import was exercised with two Adobe-authored files from a public test corpus. `one.ai` was saved by Adobe Illustrator 24.1 as a PDF-compatible AI with a Zstandard private stream. `VectorApple.ai` was saved by Adobe Illustrator CS4 as PDF-compatible AI. Nadeaumatic imported vectors from the PDF renditions and the source hashes matched afterward. Illustrator-native editing and round-trip verification require the Adobe application. [Illustrator parser test fixtures](https://github.com/opendesigndev/illustrator-parser-pdfcpu/tree/main/__tests__/fixtures)
- The signed-in Codex worker generated four distinct designs from a brief and a raster reference. A follow-up changed the selected motif while preserving its requested palette, layout, and typography. A separate live ImageGen call returned an unlettered product image, normalized and reviewed as an RGBA sRGB PNG.

Run `./script/test.sh` for the native suite. The [macOS workflow](../.github/workflows/macos.yml) runs the Python intake, design and production checks with the release runtime dependencies, including tests with decodable barcode and QR samples.
