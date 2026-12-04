# SPDX-License-Identifier: AGPL-3.0-or-later
"""Mixed-artwork CMYK output for the separate PressCheck process."""

import hashlib
import io
import json
import math
import os
from pathlib import Path
import tempfile

from nadeau_checks import preflight, finding

MAX_TOTAL_IMAGE_PIXELS = 40_000_000
MAX_IMAGES = 128
GEOMETRY_TOLERANCE = .08  # PDF points, including Ghostscript's path quantization.
PAGE_BOXES = ("/MediaBox", "/CropBox", "/TrimBox", "/BleedBox")


def run(folder, request, ghostscript_path=None):
    from presscheck import production_pdf as press

    folder = Path(folder).resolve()
    output = folder / "production.pdf"
    if output.exists() or output.is_symlink():
        raise ValueError("A production PDF already exists at this destination.")
    raw_job = request["spec"]
    if not isinstance(raw_job, dict) or len(json.dumps(raw_job, allow_nan=False).encode()) > press.MAX_JOB_BYTES:
        raise ValueError("The production job exceeds the supported size.")
    job = press.PreflightJob.model_validate(raw_job).model_dump()
    settings = press.validate_pdf_settings(raw_job.get("pdf"), require_profile=True)
    if settings["target"] != "cmyk_pdf" or job["workflow"] != "packaging" or job["color_policy"] != "cmyk":
        raise ValueError("Select a CMYK production PDF for this packaging job.")
    job["pdf"] = settings
    if any(job.get(field) is None for field in ("trim_width_mm", "trim_height_mm", "bleed_mm")):
        raise ValueError("Confirm the physical trim and bleed before exporting.")

    source_path, icc_path = Path(request["path"]), Path(request["icc_path"])
    source = press._bounded_file(source_path, press.MAX_PDF_BYTES, "RGB draft PDF")
    profile = press._bounded_file(icc_path, press.MAX_ICC_BYTES, "Printer ICC profile")
    digest = press.validate_icc(profile, settings["icc_profile"], settings["rendering_intent"],
                                settings["black_point_compensation"])
    if not source.startswith(b"%PDF-"):
        raise ValueError("The production draft is unreadable.")
    converter = press._ghostscript(ghostscript_path)
    with tempfile.TemporaryDirectory(prefix=".nadeau-press-", dir=folder) as temporary:
        stage = Path(temporary)
        draft, converted = stage / "source.pdf", stage / "candidate.pdf"
        press._private_write(draft, source)
        press._private_write(stage / "destination.icc", profile)
        press._private_write(stage / "definition.ps", press._definition(job).encode("ascii"))
        input_report = preflight(draft, {**job, "color_policy": "rgb"})
        require_clean(input_report, "RGB draft")
        if press._run([str(converter), "--version"], stage, 10).strip() != "10.08.0":
            raise ValueError("CMYK conversion requires the bundled Ghostscript 10.08.0.")
        press._run(conversion_arguments(converter, press.INTENTS[settings["rendering_intent"]],
                                        settings["black_point_compensation"]), stage, 120)
        candidate = press._bounded_file(converted, press.MAX_PDF_BYTES, "Converted PDF")
        report = preflight(converted, {**job, "icc_sha256": digest,
                                      "output_condition_identifier": settings["output_condition_identifier"]})
        require_clean(report, "Converted PDF")
        metrics = compare_content(draft, converted, profile, intent=press.INTENTS[settings["rendering_intent"]],
                                  black_point_compensation=settings["black_point_compensation"])
        if (press._bounded_file(source_path, press.MAX_PDF_BYTES, "RGB draft PDF") != source
                or press._bounded_file(icc_path, press.MAX_ICC_BYTES, "Printer ICC profile") != profile):
            raise ValueError("The source or selected output profile changed during conversion.")
        report["findings"].append(finding(
            "info", "CMYK output retained the measured vector geometry, image placements, pixel dimensions and image transparency. Image samples were checked against an independent ICC transform."))
        report["findings"].append(finding(
            "info", "This CMYK PDF carries the selected printer profile. Confirm stock, separations and printed color with the printer."))
        result = {**report, "path": str(output.resolve()), "sha256": hashlib.sha256(candidate).hexdigest(),
                  "icc_sha256": digest, "metrics": metrics}
        converted.chmod(0o600)
        os.link(converted, output)
    return result


def conversion_arguments(converter, intent, black_point_compensation):
    bpc = int(black_point_compensation)
    return [str(converter), "-q", "-dBATCH", "-dNOPAUSE", "-dSAFER", "-dPDFSTOPONWARNING", "-sDEVICE=pdfwrite",
            "-dCompatibilityLevel=1.6", "-sColorConversionStrategy=CMYK", "-sBlendConversionStrategy=Simple",
            "-dWriteObjStms=false", "-dWriteXRefStm=false", "-dAutoRotatePages=/None",
            "-sDefaultRGBProfile=%rom%iccprofiles/default_rgb.icc", "-sOutputICCProfile=destination.icc",
            f"-dRenderIntent={intent}", f"-dVectorIntent={intent}", f"-dImageIntent={intent}",
            f"-dBlackPtComp={bpc}", f"-dVectorBlackPt={bpc}", f"-dImageBlackPt={bpc}", "-dKPreserve=0",
            "-dDownsampleColorImages=false", "-dDownsampleGrayImages=false", "-dDownsampleMonoImages=false",
            "-dAutoFilterColorImages=false", "-dAutoFilterGrayImages=false",
            "-dColorImageFilter=/FlateEncode", "-dGrayImageFilter=/FlateEncode", "-dMonoImageFilter=/FlateEncode",
            "-dPassThroughJPEGImages=false", "-dPassThroughJPXImages=false",
            "-dPreserveAnnots=false", "-dPreserveMarkedContent=false",
            "--permit-file-read=destination.icc:source.pdf:definition.ps", "--permit-file-write=candidate.pdf",
            "-sOutputFile=candidate.pdf", "definition.ps", "source.pdf"]


def require_clean(report, label):
    problems = [row["message"] for row in report["findings"] if row["severity"] != "info"]
    if problems:
        raise ValueError(f"{label} did not meet production checks. " + " ".join(problems[:4]))


def approximately(a, b):
    return len(a) == len(b) and all(
        math.isfinite(float(x)) and math.isfinite(float(y)) and abs(float(x) - float(y)) <= GEOMETRY_TOLERANCE
        for x, y in zip(a, b))


def numeric_geometry(values):
    for value in values:
        if isinstance(value, str):
            continue
        if isinstance(value, (int, float)):
            yield value
        else:
            yield from numeric_geometry(tuple(value))


def paths(page):
    drawings = page.get_drawings()
    if len(drawings) > 100_000 or any(path.get("type") not in ("f", "s", "fs") for path in drawings):
        raise ValueError("Unsupported vector structure in the production PDF.")
    # pdfwrite may coalesce a fill followed by a stroke into one combined operator.
    return [(kind, path) for path in drawings for kind in path["type"]]


def compare_paths(source, output):
    if len(source) != len(output):
        raise ValueError("CMYK conversion changed the number of vector paint objects.")
    for (source_op, a), (target_op, b) in zip(source, output):
        a_items, b_items = a["items"], b["items"]
        if source_op == target_op == "f":
            # PDF fills already close subpaths. pdfwrite may also emit exact
            # point curves, whose coincident controls enclose no filled area.
            a_items, b_items = [fill_edges(items) for items in (a_items, b_items)]
        if len(a_items) == len(b_items) == 1 and a_items[0][0] == b_items[0][0] == "re":
            # Either winding paints an equivalent isolated rectangle.
            a_items, b_items = [a_items[0][:2]], [b_items[0][:2]]
        same_edges = matching_edges(a_items, b_items)
        if not same_edges and source_op == target_op == "f":
            same_edges = matching_filled_contours(a_items, b_items)
        if (source_op != target_op or not approximately(a["rect"], b["rect"])
                or (source_op == "f" and a.get("even_odd") != b.get("even_odd"))
                or (source_op == "s" and a.get("closePath") != b.get("closePath"))
                or not same_edges):
            raise ValueError("CMYK conversion changed or reordered vector paths.")
        for key in ("fill_opacity",) if source_op == "f" else ("stroke_opacity", "width"):
            if a.get(key) is not None and (b.get(key) is None or abs(a[key] - b[key]) > .005):
                raise ValueError("CMYK conversion changed vector stroke width or transparency.")


def fill_edges(items):
    return [item for item in items if item[0] != "c" or any(point != item[1] for point in item[2:])]


def matching_edges(a, b):
    return ([item[0] for item in a] == [item[0] for item in b]
            and approximately(list(numeric_geometry(a)), list(numeric_geometry(b))))


def filled_contours(items):
    contours, current = [], []

    def end_contour():
        if current:
            if current[-1][-1] != current[0][1]:
                current.append(("l", current[-1][-1], current[0][1]))
            contours.append(current[:])
            current.clear()

    for operator, *operands in items:
        if operator in ("l", "c"):
            points = tuple(tuple(point) for point in operands)
            if current and current[-1][-1] != points[0]:
                end_contour()
            current.append((operator, *points))
        elif operator == "re" and len(operands) == 2:
            end_contour()
            (left, top, right, bottom), orientation = operands
            points = [(left, top), (right, top), (right, bottom), (left, bottom)]
            if orientation == 1:
                points.reverse()
            elif orientation != -1:
                raise ValueError("Unsupported winding for a filled PDF rectangle.")
            contours.append([("l", a, b) for a, b in zip(points, points[1:] + points[:1])])
        else:
            end_contour()
            contours.append([(operator, *operands)])
    end_contour()
    return contours


def matching_filled_contours(a, b):
    source, output = filled_contours(a), filled_contours(b)
    if len(source) != len(output):
        return False
    for a, b in zip(source, output):
        if matching_edges(a, b):
            continue
        if len(a) != len(b) or a[0][0] not in ("l", "c"):
            return False
        # Filling implicitly joins the final point to the start. Preserve
        # directed edges, allowing a different vertex to start the same loop.
        if not any(item[0] == a[0][0] and approximately(item[1], a[0][1])
                   and matching_edges(a, b[i:] + b[:i]) for i, item in enumerate(b)):
            return False
    return True


def glue_hole(items, enclosing):
    operators = [item[0] for item in items]
    if operators == ["qu"]:
        quad = items[0][1]
        points = [quad.ul, quad.ur, quad.lr, quad.ll]
    elif operators == ["l"] * 4 and all(a[2] == b[1] for a, b in zip(items, items[1:] + items[:1])):
        points = [item[1] for item in items]
    else:
        raise ValueError("The production file contains an unsupported glue-knockout contour.")
    turns = [(b.x-a.x)*(c.y-b.y)-(b.y-a.y)*(c.x-b.x)
             for a, b, c in zip(points, points[1:] + points[:1], points[2:] + points[:2])]
    if not (all(turn > 0 for turn in turns) or all(turn < 0 for turn in turns)):
        raise ValueError("The glue knockout must be convex.")
    if any(not enclosing.contains(point) for point in points):
        raise ValueError("The glue knockout is outside its clipping rectangle.")
    points = [tuple(point) for point in points]
    # A hole in an even-odd clip has identical geometry in either winding
    # and may begin at any vertex.
    clockwise = [points[i:] + points[:i] for i in range(4)]
    counterclockwise = [list(reversed(loop)) for loop in clockwise]
    return list(numeric_geometry(min(clockwise + counterclockwise)))


def clipping_scopes(page):
    scopes, groups, active = [], [], []
    for entry in page.get_drawings(extended=True):
        kind, level = entry["type"], entry["level"]
        while active and active[-1][0] >= level:
            active.pop()
        if kind == "group":
            groups.append((entry["rect"], entry.get("opacity"), entry.get("blendmode")))
            continue
        if kind in ("f", "s", "fs"):
            region = page.rect
            holes = []
            for _, rect, hole in active:
                region = region & rect
                if hole and not any(approximately(hole, previous) for previous in holes):
                    holes.append(hole)
            scopes.extend((region, holes) for _ in kind)
            continue
        items = entry.get("items", [])
        operators = [item[0] for item in items]
        if kind == "clip" and operators == ["re"]:
            active.append((level, items[0][1], None))
        elif kind == "clip" and operators and operators[0] == "re" and entry.get("even_odd"):
            # NADEAU uses this exact rectangle-minus-quadrilateral clip to
            # keep process artwork off the glue tab.
            rect = items[0][1]
            active.append((level, rect, glue_hole(items[1:], rect)))
        else:
            raise ValueError("The production file contains an unsupported artwork clip.")
    return scopes, groups


def compare_clipping(source, output):
    a_scopes, a_groups = clipping_scopes(source)
    b_scopes, b_groups = clipping_scopes(output)
    if len(a_scopes) != len(b_scopes):
        raise ValueError("CMYK conversion changed artwork clipping.")
    for (a_rect, a_holes), (b_rect, b_holes) in zip(a_scopes, b_scopes):
        if (not approximately(a_rect, b_rect) or len(a_holes) != len(b_holes)
                or any(not approximately(a, b) for a, b in zip(a_holes, b_holes))):
            raise ValueError("CMYK conversion changed artwork clipping.")
    if len(a_groups) != len(b_groups) or any(
            a[1:] != b[1:] or not approximately(a[0], b[0]) for a, b in zip(a_groups, b_groups)):
        raise ValueError("CMYK conversion changed a live transparency group.")


def check_image_budget(page):
    images = {row[0]: (row[2], row[3]) for row in page.get_images(full=True)}
    if (len(images) > MAX_IMAGES or any(not 1 <= dimension <= 4096 for shape in images.values() for dimension in shape)
            or sum(width * height for width, height in images.values()) > MAX_TOTAL_IMAGE_PIXELS):
        raise ValueError("The placed images exceed the supported production pixel audit limit.")


def compare_content(source, target, profile, *, intent, black_point_compensation):
    import pikepdf
    import pymupdf
    from PIL import ImageCms

    icc = ImageCms.ImageCmsProfile(io.BytesIO(profile))
    kwargs = {"renderingIntent": intent, "flags": ImageCms.Flags.BLACKPOINTCOMPENSATION if black_point_compensation else 0}
    with pikepdf.open(source) as first, pikepdf.open(target) as second,             pymupdf.open(source) as preview, pymupdf.open(target) as press:
        if any(len(doc) != 1 for doc in (first.pages, second.pages, preview, press)):
            raise ValueError("Mixed-artwork CMYK exports require one packaging artboard.")
        for pdf in (first, second):
            if (pdf.is_encrypted or any(key in pdf.Root for key in ("/OpenAction", "/AA", "/AcroForm", "/OCProperties"))
                    or pdf.pages[0].obj.get("/Annots")):
                raise ValueError("The production copy contains unsupported editable or interactive PDF features.")
        if "/GTS_PDFXVersion" in second.docinfo:
            raise ValueError("The converted PDF carries an unexpected PDF/X claim.")
        if not approximately(preview[0].rect, press[0].rect) or preview[0].rotation != press[0].rotation:
            raise ValueError("CMYK conversion changed the physical page or its orientation.")
        for key in PAGE_BOXES:
            a, b = first.pages[0].obj.get(key), second.pages[0].obj.get(key)
            if a is None and b is None:
                continue
            # A PDF may add an explicit CropBox equal to its previous default.
            if key == "/CropBox":
                a = first.pages[0].cropbox
                b = second.pages[0].cropbox
            if a is None or b is None or not approximately(a, b):
                raise ValueError(f"CMYK conversion changed {key[1:]}.")
        if preview[0].get_text("text").strip() or press[0].get_text("text").strip():
            raise ValueError("Outline all text in the production copy before CMYK conversion.")
        a_paths, b_paths = paths(preview[0]), paths(press[0])
        compare_paths(a_paths, b_paths)
        compare_clipping(preview[0], press[0])
        source_paints = preview[0].get_bboxlog()
        target_paints = press[0].get_bboxlog()
        if len(source_paints) != len(target_paints) or any(
                a_kind not in ("fill-path", "stroke-path", "fill-image") or a_kind != b_kind
                or not approximately(a_box, b_box)
                for (a_kind, a_box), (b_kind, b_box) in zip(source_paints, target_paints)):
            raise ValueError("The converted PDF changed the size, stacking order or type of artwork.")
        for page in (preview[0], press[0]):
            check_image_budget(page)
        a_images = preview[0].get_image_info(hashes=True, xrefs=True)
        b_images = press[0].get_image_info(hashes=True, xrefs=True)
        if len(a_images) != len(b_images) or not 1 <= len(a_images) <= MAX_IMAGES or not a_paths:
            raise ValueError("The converted PDF must retain the original vector and image paint counts.")
        pixels = sum(image["width"] * image["height"] for image in a_images)
        if pixels > MAX_TOTAL_IMAGE_PIXELS:
            raise ValueError("The placed images exceed the supported production pixel audit limit.")
        for a, b in zip(a_images, b_images):
            same_placement = approximately(a["bbox"], b["bbox"]) and approximately(a["transform"], b["transform"])
            if not same_placement or any(a[key] != b[key] for key in ("width", "height", "bpc")):
                raise ValueError("CMYK conversion moved, resized or resampled a placed image.")
            if not a["xref"] or not b["xref"]:
                raise ValueError("An inline image cannot be audited for output pixels.")
            compare_image(first.get_object((a["xref"], 0)), second.get_object((b["xref"], 0)), icc, kwargs)
        return {"vector_paths": len(a_paths), "images": len(a_images), "image_pixels": pixels}


def compare_image(source, output, profile, transform_options):
    import pikepdf
    from PIL import Image, ImageChops, ImageCms

    for image in (source, output):
        if image.get("/Mask") is not None or image.get("/ImageMask"):
            raise ValueError("This image uses an unsupported image mask.")
        if image.get("/BitsPerComponent") != 8:
            raise ValueError("The mixed CMYK path requires eight-bit image samples.")
    if bool(source.get("/Interpolate", False)) != bool(output.get("/Interpolate", False)):
        raise ValueError("CMYK conversion changed placed-image interpolation.")
    a, b = source.get("/SMask"), output.get("/SMask")
    if (a is None) != (b is None):
        raise ValueError("CMYK conversion changed placed-image transparency.")
    visibility = None
    if a is not None:
        if a.get("/Matte") is not None or b.get("/Matte") is not None:
            raise ValueError("The image has a premultiplied soft mask that cannot be audited.")
        alpha, converted_alpha = (pikepdf.PdfImage(mask).as_pil_image().convert("L") for mask in (a, b))
        if alpha.size != converted_alpha.size or ImageChops.difference(alpha, converted_alpha).getbbox():
            raise ValueError("CMYK conversion changed an image's alpha pixels.")
        visibility = alpha.point(lambda v: 255 if v != 0 else 0)

    source_image, target_image = [pikepdf.PdfImage(obj).as_pil_image(apply_mask=False) for obj in (source, output)]
    if source_image.size != target_image.size or (visibility is not None and visibility.size != source_image.size):
        raise ValueError("The output changed the raster dimensions.")
    color_space = source.get("/ColorSpace")
    embedded_icc = (color_space[1].read_bytes() if isinstance(color_space, pikepdf.Array)
                    and len(color_space) > 1 and str(color_space[0]) == "/ICCBased" else None)
    if source_image.mode == "L" and embedded_icc is None and target_image.mode in ("CMYK", "L"):
        if target_image.mode == "L":
            expected = source_image
        else:
            blank = Image.new("L", source_image.size)
            expected = Image.merge("CMYK", (blank, blank, blank, ImageChops.invert(source_image)))
    elif source_image.mode in ("RGB", "L") and target_image.mode == "CMYK":
        input_profile = ImageCms.ImageCmsProfile(io.BytesIO(embedded_icc)) if embedded_icc else ImageCms.createProfile("sRGB")
        expected = ImageCms.profileToProfile(source_image, input_profile, profile, outputMode="CMYK", **transform_options)
    else:
        raise ValueError("A placed image could not be verified in an RGB, gray or CMYK space.")
    difference = ImageChops.difference(expected, target_image)
    sample_count = target_image.width * target_image.height
    if visibility is not None:
        sample_count = visibility.histogram()[255]
    if not sample_count:
        return
    for channel in difference.split():
        histogram = channel.histogram(mask=visibility)
        average = sum(level * count for level, count in enumerate(histogram)) / sample_count
        if average > 3 or sum(histogram[9:]) > sample_count * .01:
            raise ValueError("Converted image samples differ from the selected ICC transform.")
