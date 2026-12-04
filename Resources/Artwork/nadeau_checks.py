"""Read-only packaging proof checks and vector comparison sheets."""

import hashlib
import io
import math
import re
from contextlib import ExitStack
from html import escape
from pathlib import Path

MM_PER_POINT = 25.4 / 72
DIMENSION_TOLERANCE_MM = 0.1
MAX_INPUT_BYTES = 100 * 1024 * 1024
MAX_PAGES = 24
MAX_SCAN_PIXELS = 25_000_000
MAX_PROFILE_BYTES = 16 * 1024 * 1024


def source_file(value):
    path = Path(value).expanduser()
    if not path.is_file() or not 0 < path.stat().st_size <= MAX_INPUT_BYTES:
        raise ValueError("Choose a readable input file up to 100 MiB.")
    return path.resolve()


def finding(severity, message):
    return {"severity": severity, "message": message}


def run(job, request):
    operation = request.get("operation")
    if operation == "comparison":
        return comparison(Path(job), request["variants"])
    path = source_file(request["path"])
    if operation == "preflight":
        return preflight(path, request["expected"])
    if operation == "decode":
        return decode(path, request.get("expected", []))
    raise ValueError("Unknown NADEAU production operation.")


def comparison(job, variants):
    import pymupdf
    from reportlab.lib.pagesizes import A3, landscape
    from reportlab.pdfgen import canvas

    if not isinstance(variants, list) or not 2 <= len(variants) <= 16:
        raise ValueError("Select two to sixteen designs to compare.")
    target = job / "comparison.pdf"
    if target.exists():
        raise ValueError("The comparison output already exists.")
    with ExitStack() as stack:
        proofs = []
        for variant in variants:
            name = " ".join(str(variant["name"]).split())[:160]
            doc = stack.enter_context(pymupdf.open(source_file(variant["path"])))
            if not doc.is_pdf or doc.needs_pass or len(doc) != 1 or doc[0].rect.is_empty:
                raise ValueError("Each comparison design requires a readable single-page PDF.")
            proofs.append((name, doc))

        width, height = landscape(A3)
        margin, gap, header, footer, label = 36, 18, 74, 36, 32
        columns = 2
        rows = 1 if len(proofs) == 2 else 2
        per_sheet = columns * rows
        sheet_count = math.ceil(len(proofs) / per_sheet)
        cell_width = (width - 2 * margin - gap) / columns
        cell_height = (height - header - footer - (rows - 1) * gap) / rows
        scale = min(min((cell_width - 16) / doc[0].rect.width,
                        (cell_height - label - 16) / doc[0].rect.height) for _, doc in proofs)

        base = io.BytesIO()
        layout = canvas.Canvas(base, pagesize=(width, height))
        layout.setTitle("NADEAU Packaging Comparison")
        for sheet_index in range(sheet_count):
            layout.setFillColorRGB(.09, .12, .17)
            layout.setFont("Helvetica-Bold", 23)
            layout.drawString(margin, height - 46, "NADEAU Packaging Comparison")
            layout.setFillColorRGB(.25, .29, .34)
            layout.setFont("Helvetica", 10)
            layout.drawString(margin, 18, "Design review | All artwork shown at a common scale")
            layout.drawRightString(width - margin, 18, f"{sheet_index + 1} / {sheet_count}")
            layout.showPage()
        layout.save()

        output = stack.enter_context(pymupdf.open(stream=base.getvalue(), filetype="pdf"))
        for index, (name, doc) in enumerate(proofs):
            sheet_index, slot = divmod(index, per_sheet)
            row, col = divmod(slot, columns)
            x = margin + col * (cell_width + gap)
            y = header + row * (cell_height + gap)
            sheet = output[sheet_index]
            sheet.draw_rect(pymupdf.Rect(x, y, x + cell_width, y + cell_height),
                            color=(.76, .79, .83), width=.6)
            label_box = pymupdf.Rect(x + 7, y + 2, x + cell_width - 7, y + label)
            sheet.insert_htmlbox(label_box, escape(name) or f"Design {index + 1}",
                                 css="body{font: bold 12pt sans-serif; color:#17202b}")
            page = doc[0]
            art_width, art_height = page.rect.width * scale, page.rect.height * scale
            left = x + (cell_width - art_width) / 2
            top = y + label + (cell_height - label - art_height) / 2
            if page.get_contents():
                sheet.show_pdf_page(pymupdf.Rect(left, top, left + art_width, top + art_height), doc, 0)
        temporary = target.with_suffix(".tmp")
        try:
            output.save(temporary, garbage=4, deflate=True)
            temporary.replace(target)
        finally:
            temporary.unlink(missing_ok=True)
    return {"path": str(target.resolve())}


def physical_box(value, factor):
    box = [float(item) * factor for item in value]
    if len(box) != 4 or not all(math.isfinite(item) for item in box) or box[0] >= box[2] or box[1] >= box[3]:
        raise ValueError("A PDF page has an invalid physical page box.")
    return box


def profile_name(profile):
    name = {"1": "Gray", "3": "RGB", "4": "CMYK"}.get(str(profile.get("/N")))
    return f"ICCBased {name}" if name else "Unknown ICC profile"


def output_intents(pdf):
    names, profiles, identities = [], set(), set()
    invalid = False
    for intent in pdf.Root.get("/OutputIntents", []):
        identifier = str(intent.get("/OutputConditionIdentifier", "")).strip()
        profile = intent.get("/DestOutputProfile")
        color = "No embedded ICC profile"
        if profile is not None:
            color, fingerprint = inspect_output_profile(profile)
            if fingerprint:
                identities.add((identifier, fingerprint))
                profiles.add(color)
            else:
                invalid = True
        names.append(f"{identifier[:200]} ({color})" if identifier else color)
    return names, profiles, identities, invalid


def inspect_output_profile(profile):
    import pikepdf

    if not isinstance(profile, pikepdf.Stream):
        return "Invalid ICC profile", None
    try:
        data = profile.read_bytes()
    except pikepdf.PdfError:
        return "Invalid ICC profile", None
    expected_signatures = {"1": b"GRAY", "3": b"RGB ", "4": b"CMYK"}
    if (not 132 <= len(data) <= MAX_PROFILE_BYTES or int.from_bytes(data[:4], "big") != len(data)
            or data[8] not in (2, 4) or data[36:40] != b"acsp"
            or data[16:20] != expected_signatures.get(str(profile.get("/N")))
            or data[20:24] not in (b"XYZ ", b"Lab ")):
        return "Invalid ICC profile", None
    return profile_name(profile), hashlib.sha256(data).hexdigest()


DEVICE_OPERATORS = {"g": "/DeviceGray", "rg": "/DeviceRGB", "k": "/DeviceCMYK"}
DEVICE_DEFAULTS = {"/DeviceGray": "/DefaultGray", "/DeviceRGB": "/DefaultRGB", "/DeviceCMYK": "/DefaultCMYK"}
FILL_OPERATORS = {"f", "F", "f*", "B", "B*", "b", "b*"}
STROKE_OPERATORS = {"S", "s", "B", "B*", "b", "b*"}
TEXT_OPERATORS = {"Tj", "TJ", "'", '"'}


def color_space(value, resources, depth=0):
    import pikepdf

    if value is None or depth > 8:
        return "Unresolved color space"
    names = resources.get("/ColorSpace", {})
    if isinstance(value, pikepdf.Array):
        if not value:
            return "Unresolved color space"
        kind = str(value[0])
        if kind == "/ICCBased" and len(value) > 1:
            return profile_name(value[1])
        if kind == "/Indexed" and len(value) > 1:
            return f"Indexed {color_space(value[1], resources, depth + 1)}"
        if kind == "/Separation" and len(value) > 1:
            return f"Separation: {str(value[1]).lstrip('/')[:160]}"
        if kind == "/DeviceN" and len(value) > 1:
            return "DeviceN: " + ", ".join(str(ink).lstrip("/")[:160] for ink in list(value[1])[:32])
    else:
        kind = str(value)
        mapped = names.get(DEVICE_DEFAULTS.get(kind, kind))
        if mapped is not None and str(mapped) != kind:
            return color_space(mapped, resources, depth + 1)
    return kind.lstrip("/")[:160] or "Unresolved color space"


def painted_spaces(page):
    """Walk paints and referenced forms without assuming the PDF display gamut."""
    import pikepdf

    spaces, caveats, visited = set(), set(), set()

    def visit(container, resources, initial, depth):
        stroke, fill, text_mode, type3 = initial
        source = container.obj if isinstance(container, pikepdf.Page) else container
        marker = (tuple(source.objgen), initial)
        if marker[0] != (0, 0):
            if marker in visited:
                return
            visited.add(marker)
        if depth > 24 or len(visited) > 10_000:
            caveats.add("Nested PDF artwork exceeded the color inspection limit.")
            return
        group = source.get("/Group", {})
        if "/CS" in group:
            spaces.add(color_space(group["/CS"], resources))
        states = []
        for operands, operator in pikepdf.parse_content_stream(container):
            op = str(operator)
            if op == "q":
                states.append((stroke, fill, text_mode, type3))
            elif op == "Q" and states:
                stroke, fill, text_mode, type3 = states.pop()
            elif op.lower() in DEVICE_OPERATORS or op in ("cs", "CS"):
                color = DEVICE_OPERATORS.get(op.lower()) or operands[0]
                if op.isupper():
                    stroke = color_space(color, resources)
                else:
                    fill = color_space(color, resources)
            elif op in FILL_OPERATORS or op in STROKE_OPERATORS:
                if op in FILL_OPERATORS:
                    spaces.add(fill)
                if op in STROKE_OPERATORS:
                    spaces.add(stroke)
            elif op == "Tf":
                font = resources.get("/Font", {}).get(str(operands[0]), {})
                type3 = str(font.get("/Subtype", "")) == "/Type3"
            elif op == "Tr":
                text_mode = int(operands[0])
            elif op in TEXT_OPERATORS:
                if text_mode in (0, 2, 4, 6):
                    spaces.add(fill)
                if text_mode in (1, 2, 5, 6):
                    spaces.add(stroke)
                if type3 and text_mode not in (3, 7):
                    caveats.add("Type 3 font glyph paints require a separate color check.")
            elif op == "sh":
                shade = resources.get("/Shading", {}).get(str(operands[0]), {})
                spaces.add(color_space(shade.get("/ColorSpace"), resources))
            elif op == "gs":
                state = resources.get("/ExtGState", {}).get(str(operands[0]), {})
                if str(state.get("/SMask", "/None")) != "/None":
                    caveats.add("Soft mask color effects require a separate check.")
            elif op in ("Do", "INLINE IMAGE"):
                obj = (resources.get("/XObject", {}).get(str(operands[0]), {}) if op == "Do"
                       else operands[0].obj)
                subtype = str(obj.get("/Subtype", "/Image" if op == "INLINE IMAGE" else ""))
                if subtype == "/Image":
                    spaces.add(fill if obj.get("/ImageMask", False)
                               else color_space(obj.get("/ColorSpace"), resources))
                elif subtype == "/Form":
                    visit(obj, obj.get("/Resources", resources), (stroke, fill, text_mode, type3), depth + 1)
                else:
                    caveats.add("An unsupported PDF XObject requires a separate color check.")

    resources = page.resources
    default = color_space("/DeviceGray", resources)
    visit(page, resources, (default, default, 0, False), 0)
    if page.obj.get("/Annots"):
        caveats.add("PDF annotation appearances require a separate color check.")
    return sorted(spaces), sorted(caveats)


def preflight(path, expected):
    import pikepdf
    import pymupdf

    trim_expected = [float(expected["trim_width_mm"]), float(expected["trim_height_mm"])]
    bleed_expected = float(expected["bleed_mm"])
    policy = expected.get("color_policy", "review_rgb")
    profile_expected = expected.get("icc_sha256") or ""
    condition_expected = expected.get("output_condition_identifier") or ""
    if (not all(math.isfinite(dimension) and 0 < dimension <= 5000 for dimension in trim_expected)
            or not math.isfinite(bleed_expected) or not 0 <= bleed_expected <= 300
            or policy not in ("review_rgb", "rgb", "cmyk")
            or not isinstance(profile_expected, str)
            or (profile_expected and not re.fullmatch("[0-9a-fA-F]{64}", profile_expected))
            or not isinstance(condition_expected, str) or len(condition_expected) > 256):
        raise ValueError("Enter valid trim dimensions, bleed, color policy and output intent details.")
    pages, findings = [], []
    with pikepdf.open(path) as pdf, pymupdf.open(path) as preview:
        if not 1 <= len(pdf.pages) <= MAX_PAGES or len(preview) != len(pdf.pages):
            raise ValueError(f"Use a readable PDF with one to {MAX_PAGES} pages.")
        intents, profiles, identities, invalid_intent = output_intents(pdf)
        if policy == "cmyk" and "ICCBased CMYK" not in profiles:
            findings.append(finding("warning", "No embedded CMYK output intent was found. Confirm the output profile with the printer."))
        if invalid_intent:
            findings.append(finding("warning", "An embedded output profile has an invalid ICC header."))
        if (profile_expected or condition_expected) and not any(
                (not profile_expected or fingerprint == profile_expected.lower())
                and (not condition_expected or identifier == condition_expected)
                for identifier, fingerprint in identities):
            findings.append(finding("error", "The embedded output intent does not match the selected printer profile and output condition."))
        for number, page in enumerate(pdf.pages, 1):
            prefix = f"Page {number}"
            unit = float(page.obj.get("/UserUnit", 1))
            if not math.isfinite(unit) or not 0 < unit <= 75_000 or preview[number - 1].rect.is_empty:
                raise ValueError(f"{prefix} has an invalid PDF page scale.")
            factor = unit * MM_PER_POINT
            media = physical_box(page.mediabox, factor)
            trim = physical_box(page.trimbox, factor)
            bleed = physical_box(page.bleedbox, factor)
            measured = [trim[2] - trim[0], trim[3] - trim[1]]
            edges = [trim[0] - bleed[0], bleed[3] - trim[3], bleed[2] - trim[2], trim[1] - bleed[1]]
            spaces, caveats = painted_spaces(page)
            pages.append({"page": number, "trim_width_mm": round(measured[0], 4),
                          "trim_height_mm": round(measured[1], 4),
                          "bleed_mm": [round(edge, 4) for edge in edges],
                          "color_spaces": spaces, "output_intents": intents})
            for box_name in ("/TrimBox", "/BleedBox"):
                if box_name not in page.obj:
                    findings.append(finding("warning", f"{prefix} has no explicit {box_name[1:]}. Its effective box is shown."))
            if any(abs(actual - wanted) > DIMENSION_TOLERANCE_MM for actual, wanted in zip(measured, trim_expected)):
                findings.append(finding("error", f"{prefix} trim measures {measured[0]:.2f} × {measured[1]:.2f} mm. Expected {trim_expected[0]:.2f} × {trim_expected[1]:.2f} mm."))
            if any(abs(edge - bleed_expected) > DIMENSION_TOLERANCE_MM for edge in edges):
                findings.append(finding("error", f"{prefix} bleed edges are {', '.join(f'{edge:.2f}' for edge in edges)} mm in left, top, right, bottom order. Expected {bleed_expected:.2f} mm each."))
            if any(edge < -DIMENSION_TOLERANCE_MM for edge in edges) or (
                    bleed[0] < media[0] - DIMENSION_TOLERANCE_MM or bleed[1] < media[1] - DIMENSION_TOLERANCE_MM
                    or bleed[2] > media[2] + DIMENSION_TOLERANCE_MM or bleed[3] > media[3] + DIMENSION_TOLERANCE_MM):
                findings.append(finding("error", f"{prefix} trim, bleed and media boxes do not nest."))
            for space in spaces:
                base = space.removeprefix("Indexed ")
                rgb_or_lab = base in ("DeviceRGB", "CalRGB", "ICCBased RGB", "Lab")
                cmyk = base in ("DeviceCMYK", "ICCBased CMYK")
                gray = base in ("DeviceGray", "CalGray", "ICCBased Gray")
                if (policy == "cmyk" and rgb_or_lab) or (policy == "rgb" and cmyk):
                    findings.append(finding("error", f"{prefix} uses {space} under the {policy.upper()} policy."))
                if not (rgb_or_lab or cmyk or gray):
                    findings.append(finding("warning", f"{prefix} uses {space}. Confirm its treatment with the printer."))
            if not spaces:
                findings.append(finding("warning", f"{prefix} contains no recognized painted color."))
            findings.extend(finding("warning", f"{prefix}: {note}") for note in caveats)
    if not findings:
        findings.append(finding("info", "Measured trim, bleed and recognized process colors meet the entered checks."))
    return {"pages": pages, "findings": findings}


def decode(path, expected):
    import pymupdf
    import zxingcpp
    from PIL import Image, ImageOps, ImageSequence

    if (not isinstance(expected, list) or len(expected) > 128
            or any(not isinstance(value, str) or not value or len(value) > 5000 for value in expected)):
        raise ValueError("Supply up to 128 nonempty expected barcode payloads.")
    desired, observed, codes = set(expected), set(), []
    findings = [finding("info", "ZXing-C++ decodes this file for content review. Formal print-quality grading requires a calibrated verifier on the printed sample.")]

    def read(image, number):
        for symbol in zxingcpp.read_barcodes(image, text_mode=zxingcpp.TextMode.Plain):
            text = symbol.text
            observed.add(text)
            codes.append({"page": number, "format": str(symbol.format), "text": text,
                          "matches_expected": text in desired if desired else None})
    with path.open("rb") as source:
        is_pdf = b"%PDF-" in source.read(1024)
    if is_pdf:
        with pymupdf.open(path) as doc:
            if not doc.is_pdf or doc.needs_pass or not 1 <= len(doc) <= MAX_PAGES:
                raise ValueError(f"Use a readable PDF with one to {MAX_PAGES} pages.")
            for number, page in enumerate(doc, 1):
                area = page.rect.width * page.rect.height
                if area <= 0 or not math.isfinite(area):
                    raise ValueError(f"Page {number} has an invalid PDF page size.")
                scale = min(300 / 72, math.sqrt(MAX_SCAN_PIXELS / area), 10_000 / max(page.rect.width, page.rect.height))
                if scale < 300 / 72:
                    findings.append(finding("warning", f"Page {number} was scanned at {scale * 72:.0f} dpi due to its page size. Use a code crop for finer inspection."))
                pixmap = page.get_pixmap(matrix=pymupdf.Matrix(scale, scale), colorspace=pymupdf.csGRAY,
                                         alpha=False, annots=False)
                read(Image.frombytes("L", (pixmap.width, pixmap.height), pixmap.samples), number)
    else:
        with Image.open(path) as source:
            if getattr(source, "n_frames", 1) > MAX_PAGES:
                raise ValueError(f"Use an image with up to {MAX_PAGES} frames.")
            for number, frame in enumerate(ImageSequence.Iterator(source), 1):
                if frame.width * frame.height > MAX_SCAN_PIXELS:
                    raise ValueError("Use an image under 25 megapixels or crop around the codes.")
                rgba = ImageOps.exif_transpose(frame).convert("RGBA")
                background = Image.new("RGBA", rgba.size, "white")
                read(Image.alpha_composite(background, rgba).convert("L"), number)
    if not codes:
        findings.append(finding("warning", "No barcode or QR code decoded from this input."))
    if missing := desired - observed:
        findings.append(finding("error", f"{len(missing)} expected payload(s) did not decode from this file."))
    if desired and (observed - desired):
        findings.append(finding("warning", f"{len(observed - desired)} decoded payload(s) were outside the expected list."))
    return {"codes": codes, "findings": findings}
