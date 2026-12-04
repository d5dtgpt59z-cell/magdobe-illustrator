"""Read and classify structural centerlines into Magdobe's top-left, point-based canvas."""

from dataclasses import dataclass, replace
from hashlib import sha256
from io import BytesIO
from pathlib import Path
import math
import json
import os
import re
import shutil
import subprocess
import tempfile
import uuid
import zlib
from xml.etree import ElementTree as ET

from defusedxml.ElementTree import fromstring


MAX_SOURCE = 100 * 1024 * 1024
MAX_PATHS = 20_000
MAX_ANCHORS = 200_000
MAX_DEPTH = 64
MAX_PDF_OPERATORS = 1_000_000
POINTS_PER_MM = 72 / 25.4
SVG = "http://www.w3.org/2000/svg"
INKSCAPE = "http://www.inkscape.org/namespaces/inkscape"
XLINK = "http://www.w3.org/1999/xlink"
NUMBER = r"[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?"
SVG_UNIT = {"": .75, "px": .75, "pt": 1, "pc": 12, "in": 72, "mm": POINTS_PER_MM,
            "cm": 10 * POINTS_PER_MM, "q": POINTS_PER_MM / 4}
ROLE_NAMES = {
    "cut": ("cut", "cut line", "cut lines", "cut contour", "cut path", "die cut", "die cut line",
            "knife", "knife line", "kiss cut", "through cut", "diecutline", "die cutter"),
    "crease": ("crease", "creases", "crease line", "crease lines", "fold", "folds", "fold line", "fold lines",
               "score", "score line", "rill"),
    "perforation": ("perforation", "perforations", "perf", "perf line", "perforated line"),
    "glue": ("glue", "glue area", "glue areas", "glue flap", "glue zone", "adhesive", "gluing area", "paste area"),
    "bleed": ("bleed", "bleed line", "bleed area", "bleed guide", "bleed outline", "bleed box"),
    "registration": ("registration", "registration mark", "registration marks", "register marks"),
}
ROLE_KEYS = {label.replace(" ", ""): role for role, labels in ROLE_NAMES.items() for label in labels}
NO_ROLE = "unclassified"
REFERENCE = "reference"
ARTWORK = {"reference", "artwork", "barcode", "legend", "dimensions", "foil", "emboss", "deboss", "whiteink", "varnish",
           "graphic", "graphics", "art", "text", "nutritionfacts", "regulatorycopy"}


def classify(label):
    # Use known production names only. RGB/CMYK appearance and line dashes cannot identify tooling.
    words = re.sub(r"[^a-z0-9]+", " ", label.casefold().lstrip("/")).strip()
    key = re.sub(r"\d+$", "", words.replace(" ", ""))
    return ROLE_KEYS.get(key)


def layer_role(label, inherited):
    if not label:
        return inherited
    lead = label.split("/", 1)[0].split(":", 1)[0].strip()
    if re.sub(r"[^a-z]", "", lead.lower()) in ARTWORK:
        return REFERENCE
    return classify(label) or classify(lead) or inherited


@dataclass(frozen=True)
class Affine:
    a: float = 1
    b: float = 0
    c: float = 0
    d: float = 1
    e: float = 0
    f: float = 0

    def __matmul__(self, other):
        a, b, c, d, e, f = self.a, self.b, self.c, self.d, self.e, self.f
        return Affine(a * other.a + c * other.b, b * other.a + d * other.b,
                      a * other.c + c * other.d, b * other.c + d * other.d,
                      a * other.e + c * other.f + e, b * other.e + d * other.f + f)

    def point(self, x, y):
        transformed = (self.a * x + self.c * y + self.e, self.b * x + self.d * y + self.f)
        if not all(math.isfinite(n) and abs(n) <= 10_000_000 for n in transformed):
            raise ValueError("A dieline coordinate is invalid or outside Magdobe's supported range.")
        return transformed

    @property
    def stroke_scale(self):
        return max(math.hypot(self.a, self.b), math.hypot(self.c, self.d))


def point_dict(xy):
    return {"x": xy[0], "y": xy[1]}


class Contour:
    def __init__(self, start):
        self.anchors = [self.anchor(start)]
        self.closed = False

    @staticmethod
    def anchor(xy):
        return {"id": str(uuid.uuid4()), "point": point_dict(xy)}

    def line(self, point):
        self.anchors.append(self.anchor(point))

    def curve(self, first, second, point):
        self.anchors[-1]["outgoing"] = point_dict(first)
        anchor = self.anchor(point)
        anchor["incoming"] = point_dict(second)
        self.anchors.append(anchor)

    def close(self):
        self.closed = True
        if len(self.anchors) > 1 and self.anchors[-1]["point"] == self.anchors[0]["point"]:
            end = self.anchors.pop()
            if "incoming" in end:
                self.anchors[0]["incoming"] = end["incoming"]


class Inspection:
    def __init__(self):
        self.paths = []
        self.warnings = []
        self.anchor_count = 0

    def warn(self, message):
        if message not in self.warnings:
            self.warnings.append(message)

    def add(self, contour, name, role, stroke_width):
        if len(contour.anchors) < 2:
            return
        self.anchor_count += len(contour.anchors)
        if len(self.paths) >= MAX_PATHS or self.anchor_count > MAX_ANCHORS:
            raise ValueError("This dieline exceeds Magdobe's supported number of paths or anchors.")
        if not math.isfinite(stroke_width) or stroke_width < 0 or stroke_width > 10_000_000:
            raise ValueError("A dieline stroke width is outside Magdobe's supported range.")
        self.paths.append({"name": name[:200], "role": role, "anchors": contour.anchors,
                           "closed": contour.closed, "stroke_width": stroke_width})


def numbers(value):
    result = [float(token) for token in re.findall(NUMBER, value)]
    if re.sub(NUMBER, "", value).strip(" ,\t\r\n") or not all(map(math.isfinite, result)):
        raise ValueError("The SVG contains an invalid numeric value.")
    return result


def svg_length(value, default=None):
    if value is None:
        return default
    match = re.fullmatch(rf"\s*({NUMBER})\s*([a-zA-Z]*)\s*", value)
    if not match or match[2].lower() not in SVG_UNIT or not math.isfinite(float(match[1])):
        raise ValueError("Use SVG dieline coordinates in user units or absolute units.")
    unit = match[2].lower()
    return float(match[1]) * SVG_UNIT[unit], unit


def svg_user_length(attributes, key, default=0):
    value, _ = svg_length(attributes.get(key), (default * .75, ""))
    return value / .75


def svg_transform(value):
    result = Affine()
    for op, args in re.findall(r"([a-zA-Z]+)\s*\(([^()]*)\)", value):
        n = numbers(args)
        if op == "matrix" and len(n) == 6:
            transform = Affine(*n)
        elif op == "translate" and len(n) in (1, 2):
            transform = Affine(e=n[0], f=n[1] if len(n) == 2 else 0)
        elif op == "scale" and len(n) in (1, 2):
            transform = Affine(a=n[0], d=n[-1])
        elif op == "rotate" and len(n) in (1, 3):
            angle = math.radians(n[0])
            c, s = math.cos(angle), math.sin(angle)
            transform = Affine(c, s, -s, c)
            if len(n) == 3:
                x, y = n[1:]
                transform = Affine(e=x, f=y) @ transform @ Affine(e=-x, f=-y)
        elif op in ("skewX", "skewY") and len(n) == 1:
            tangent = math.tan(math.radians(n[0]))
            transform = Affine(c=tangent) if op == "skewX" else Affine(b=tangent)
        else:
            raise ValueError(f"Unsupported SVG transform: {op}.")
        result = result @ transform
    if re.sub(r"[a-zA-Z]+\s*\([^()]*\)", "", value).strip(" ,\t\r\n"):
        raise ValueError("The SVG contains an invalid transform.")
    return result


def svg_viewport(root, inspection):
    vb = numbers(root.get("viewBox", ""))
    if vb and (len(vb) != 4 or min(vb[2:]) <= 0):
        raise ValueError("The SVG viewBox has invalid dimensions.")
    width_source, height_source = root.get("width"), root.get("height")
    width, w_unit = svg_length(width_source if width_source and not width_source.endswith("%") else None,
                              (vb[2] * .75, "") if vb else (None, ""))
    height, h_unit = svg_length(height_source if height_source and not height_source.endswith("%") else None,
                               (vb[3] * .75, "") if vb else (None, ""))
    if width is None or height is None or min(width, height) <= 0:
        raise ValueError("The SVG needs a positive width and height or a viewBox.")
    explicit = w_unit not in ("", "px") and h_unit not in ("", "px")
    if not explicit:
        inspection.warn("SVG dimensions use the 96 px/in convention. Confirm physical dimensions with the supplier.")
    if not vb:
        return width, height, Affine(a=.75, d=.75), explicit
    x, y, w, h = vb
    sx, sy = width / w, height / h
    align, *mode = (root.get("preserveAspectRatio") or "xMidYMid meet").split()
    if align == "none":
        return width, height, Affine(a=sx, d=sy, e=-x * sx, f=-y * sy), explicit
    match = re.fullmatch(r"x(Min|Mid|Max)Y(Min|Mid|Max)", align)
    if not match or mode not in ([], ["meet"], ["slice"]):
        raise ValueError("Unsupported SVG preserveAspectRatio setting.")
    scale = max(sx, sy) if mode == ["slice"] else min(sx, sy)
    alignments = {"Min": 0, "Mid": .5, "Max": 1}
    return width, height, Affine(a=scale, d=scale, e=(width - w * scale) * alignments[match[1]] - x * scale,
                                 f=(height - h * scale) * alignments[match[2]] - y * scale), explicit


def svg_path(tag, a):
    def length(key, default=0):
        return svg_user_length(a, key, default)

    if tag == "path":
        return a.get("d", "")
    if tag == "line":
        return f"M{length('x1')},{length('y1')} L{length('x2')},{length('y2')}"
    if tag in ("polygon", "polyline"):
        coords = numbers(a.get("points", ""))
        if len(coords) < 4 or len(coords) % 2:
            raise ValueError("An SVG polyline or polygon has a missing coordinate.")
        joined = " ".join(f"{x},{y}" for x, y in zip(coords[::2], coords[1::2]))
        return "M" + joined + (" Z" if tag == "polygon" else "")
    if tag == "rect":
        x, y, w, h = (length(k) for k in ("x", "y", "width", "height"))
        if w <= 0 or h <= 0:
            return ""
        rx, ry = length("rx", length("ry")), length("ry", length("rx"))
        rx, ry = min(rx, w / 2), min(ry, h / 2)
        if rx <= 0 or ry <= 0:
            return f"M{x},{y} h{w} v{h} h{-w} Z"
        return (f"M{x + rx},{y} H{x + w - rx} A{rx},{ry} 0 0 1 {x + w},{y + ry}"
                f" V{y + h - ry} A{rx},{ry} 0 0 1 {x + w - rx},{y + h}"
                f" H{x + rx} A{rx},{ry} 0 0 1 {x},{y + h - ry}"
                f" V{y + ry} A{rx},{ry} 0 0 1 {x + rx},{y} Z")
    x, y = length("cx"), length("cy")
    rx, ry = (length("r"), length("r")) if tag == "circle" else (length("rx"), length("ry"))
    if rx <= 0 or ry <= 0:
        return ""
    return (f"M{x - rx},{y} A{rx},{ry} 0 1 0 {x + rx},{y} "
            f"A{rx},{ry} 0 1 0 {x - rx},{y} Z")


def svg_contours(data, matrix, inspection):
    from svgpathtools import Arc, CubicBezier, Line, QuadraticBezier, parse_path

    def transformed(value):
        return matrix.point(value.real, value.imag)

    # Keep independent SVG subpaths separate, including subpaths starting at a preceding endpoint.
    # svgpathtools combines coincident endpoints when asked for continuous_subpaths().
    letters = set(re.findall(r"[A-Za-z]", data))
    if data.strip() and (not re.match(r"\s*[mM]", data) or letters - set("AaCcEeHhLlMmQqSsTtVvZz")):
        raise ValueError("An SVG path has an unsupported command.")
    previous = None
    for chunk in re.findall(r"[mM][^mM]*", data):
        # An initial relative move may depend on the last subpath endpoint. Resolve that below.
        if chunk[0] == "m" and previous is not None:
            match = re.match(rf"m\s*({NUMBER})[\s,]*({NUMBER})", chunk)
            if not match:
                raise ValueError("An SVG path has an invalid move command.")
            x, y = previous.real + float(match[1]), previous.imag + float(match[2])
            # Remaining unnamed coordinate pairs are relative lineto commands after a relative move.
            rest = chunk[match.end():].lstrip(" ,\t\r\n")
            chunk = f"M{x},{y}" + (" l" if rest and re.match(NUMBER, rest) else " ") + rest
        part = parse_path(chunk)
        if not part:
            match = re.match(rf"[mM]\s*({NUMBER})[\s,]*({NUMBER})", chunk)
            if match:
                previous = complex(float(match[1]), float(match[2]))
            continue
        contour = Contour(transformed(part.start))
        for segment in part:
            if isinstance(segment, Line):
                contour.line(transformed(segment.end))
            elif isinstance(segment, QuadraticBezier):
                first = segment.start + (2 / 3) * (segment.control - segment.start)
                second = segment.end + (2 / 3) * (segment.control - segment.end)
                contour.curve(transformed(first), transformed(second), transformed(segment.end))
            elif isinstance(segment, CubicBezier):
                contour.curve(transformed(segment.control1), transformed(segment.control2), transformed(segment.end))
            elif isinstance(segment, Arc):
                inspection.warn("SVG circular and elliptical arcs use cubic Bézier approximations in the editor. Use the original for tooling.")
                count = max(1, math.ceil(abs(segment.delta) / 30))
                for curve in segment.as_cubic_curves(count):
                    contour.curve(transformed(curve.control1), transformed(curve.control2), transformed(curve.end))
        if re.search(r"[zZ]\s*$", chunk):
            contour.close()
        previous = part.end
        yield contour


SVG_PATH_TAGS = {"path", "line", "polygon", "polyline", "rect", "circle", "ellipse"}
SVG_SOURCE_TAGS = SVG_PATH_TAGS | {"svg", "g", "a", "defs", "use"}
SVG_GEOMETRY_ATTRIBUTES = {
    "id", "width", "height", "viewBox", "preserveAspectRatio", "transform", "d", "points", "x", "y",
    "x1", "x2", "y1", "y2", "rx", "ry", "cx", "cy", "r",
}
SVG_SOURCE_ART = {"text", "image", "foreignObject", "switch", "symbol", "svg"}


def xml_tag(element):
    return element.tag.rsplit("}", 1)[-1]


def svg_clean_geometry(element):
    # Inkscape receives only local geometry. This drops scripts, references to files,
    # stylesheets, processing instructions, embedded documents and external URLs.
    tag = xml_tag(element)
    if tag not in SVG_SOURCE_TAGS:
        return None
    if tag == "a":
        tag = "g"
    attrs = {key: value for key, value in element.attrib.items() if key in SVG_GEOMETRY_ATTRIBUTES}
    if tag == "use":
        reference = element.get("href") or element.get(f"{{{XLINK}}}href", "")
        if reference.startswith("#"):
            attrs["href"] = reference
        else:
            return None
    if tag in SVG_PATH_TAGS:
        attrs.update({"fill": "none", "stroke": "#000", "stroke-width": "0.00001"})
    cleaned = ET.Element(tag, attrs)
    for child in element:
        clean_child = svg_clean_geometry(child)
        if clean_child is not None:
            cleaned.append(clean_child)
    return cleaned


def path_extents(paths):
    from svgpathtools import CubicBezier

    def value(point):
        return complex(point["x"], point["y"])

    x_min, x_max, y_min, y_max = math.inf, -math.inf, math.inf, -math.inf
    for path in paths:
        anchors = path["anchors"]
        following = anchors[1:] + (anchors[:1] if path["closed"] else [])
        for left, right in zip(anchors, following):
            start, end = value(left["point"]), value(right["point"])
            if "outgoing" in left or "incoming" in right:
                curve = CubicBezier(start, value(left.get("outgoing", left["point"])),
                                    value(right.get("incoming", right["point"])), end)
                x0, x1, y0, y1 = curve.bbox()
            else:
                x0, x1 = sorted((start.real, end.real))
                y0, y1 = sorted((start.imag, end.imag))
            x_min, x_max = min(x_min, x0), max(x_max, x1)
            y_min, y_max = min(y_min, y0), max(y_max, y1)
    return x_min, y_min, x_max - x_min, y_max - y_min


def inkscape_inspect(root, inspection, environment):
    exe = next((path for path in (
        os.environ.get("MAGDOBE_INKSCAPE"), "/Applications/Inkscape.app/Contents/MacOS/inkscape",
        "/opt/homebrew/bin/inkscape", "/usr/local/bin/inkscape", shutil.which("inkscape"),
    ) if path and os.path.isfile(path) and os.access(path, os.X_OK)), None)
    if not exe:
        inspection.warn("Inkscape was unavailable for independent SVG inspection.")
        return False

    try:
        cleaned = svg_clean_geometry(root)
        cleaned.set("xmlns", SVG)
        geometry_id = "magdobe-nadeau-query-" + uuid.uuid4().hex
        cleaned.set("id", geometry_id)
        with tempfile.TemporaryDirectory(prefix="magdobe-nadeau-svg-") as directory:
            source = Path(directory) / "geometry.svg"
            ET.ElementTree(cleaned).write(source, encoding="utf-8", xml_declaration=True)
            result = subprocess.run([str(Path(exe).resolve()), "--query-all", str(source)], cwd=directory,
                                    capture_output=True, timeout=20, text=True, check=True, env=environment)
            records = [line.rsplit(",", 4) for line in result.stdout.splitlines()]
            geometry = next(record[1:] for record in records if len(record) == 5 and record[0] == geometry_id)
            observed = tuple(float(value) * .75 for value in geometry)
            if not all(map(math.isfinite, observed)):
                raise ValueError("No finite SVG geometry bounds")
            expected = path_extents(inspection.paths)
            # Allow rounding in the command's output and the display conversion of arcs.
            if not all(math.isclose(a, b, abs_tol=.02, rel_tol=1e-5) for a, b in zip(observed, expected)):
                inspection.warn("Inkscape reported different bounds for the sanitized SVG. Compare the imported geometry against the original.")
                return False
        return True
    except (OSError, subprocess.SubprocessError, StopIteration, ValueError):
        inspection.warn("Inkscape could not confirm geometry bounds in the sanitized SVG.")
        return False


def svg_print_boxes(root, width, height, inspection):
    # Recognize the existing Magdobe production SVG metadata convention.
    for element in root:
        if xml_tag(element) != "metadata" or element.get("id") != "magdobe-production-job":
            continue
        try:
            spec = json.loads(element.text or "")
            trim_width = float(spec["trim_width_mm"]) * POINTS_PER_MM
            trim_height = float(spec["trim_height_mm"]) * POINTS_PER_MM
            bleed = float(spec["bleed_mm"]) * POINTS_PER_MM
            if (min(trim_width, trim_height) > 0 and bleed >= 0
                    and abs(trim_width + 2 * bleed - width) <= 0.02
                    and abs(trim_height + 2 * bleed - height) <= 0.02):
                return rect(bleed, bleed, trim_width, trim_height), rect(0, 0, width, height)
        except (TypeError, KeyError, ValueError):
            pass
        inspection.warn("Magdobe production SVG metadata did not match the physical page dimensions.")
    return None, None


def inspect_svg(data, page_index, inspection, environment):
    if page_index != 0:
        raise ValueError("An SVG dieline contains one page.")
    root = fromstring(data, forbid_entities=True, forbid_external=True)
    if root.tag not in ("svg", f"{{{SVG}}}svg"):
        raise ValueError("Choose an SVG document.")
    width, height, transform, explicit = svg_viewport(root, inspection)
    if root.get("data-structure-status") == "prototype_unverified":
        inspection.warn("This SVG is an unverified structural prototype. Confirm the physical geometry with your supplier.")
    ids = {}
    for element in root.iter():
        ident = element.get("id")
        if ident:
            if ident in ids:
                raise ValueError("The SVG contains duplicate IDs. Export it again with unique IDs.")
            ids[ident] = element
        if xml_tag(element) == "style":
            # CSS paint is not part of the structural centerline. CSS geometry must be flattened.
            if re.search(r"(?:^|[;{])\s*(?:transform(?:-origin|-box)?|[dxy]|[cr][xy]|r|width|height)\s*:",
                         element.text or "", re.I):
                raise ValueError("Flatten SVG stylesheet geometry and transforms before importing the dieline.")

    def visit(element, matrix, role, name, style, hidden, active, depth):
        if depth > MAX_DEPTH:
            raise ValueError("The SVG structure is too deeply nested.")
        tag = xml_tag(element)
        a = element.attrib
        label = a.get(f"{{{INKSCAPE}}}label") or a.get("id", "")
        title = next((item.text for item in element if xml_tag(item) == "title" and item.text), None)
        explicit_role = a.get("data-production-role")
        if explicit_role:
            role = layer_role(explicit_role, NO_ROLE)
        else:
            role = layer_role(title or label, role)
        name = title or label or name
        properties = dict(item.split(":", 1) for item in a.get("style", "").split(";") if ":" in item)
        properties = {key.strip().lower(): value.strip() for key, value in properties.items()}
        if set(properties).intersection({"x", "y", "d", "rx", "ry", "cx", "cy", "r", "width", "height",
                                         "transform-box", "transform-origin"}):
            raise ValueError("Convert SVG inline CSS geometry to vector attributes before importing.")
        transform = properties.get("transform", a.get("transform", ""))
        matrix = matrix @ svg_transform("" if transform == "none" else transform)
        hidden = hidden or properties.get("display", a.get("display")) == "none"
        style = {**style, **{key: a[key] for key in ("stroke-width", "visibility") if key in a},
                 **{key: properties[key] for key in ("stroke-width", "visibility") if key in properties}}
        for effect in ("clip-path", "mask", "filter"):
            if properties.get(effect, a.get(effect, "none")) != "none":
                inspection.warn("SVG blend, clip, filter and mask effects are source-only. The editor shows unclipped structural centerlines.")
        if tag in SVG_PATH_TAGS:
            if hidden or style.get("visibility") in ("hidden", "collapse"):
                inspection.warn("Hidden SVG paths are included for structural review.")
            stroke = svg_user_length(style, "stroke-width", .35) * matrix.stroke_scale
            if a.get("vector-effect") == "non-scaling-stroke":
                stroke = svg_user_length(style, "stroke-width", .35) * .75
            for contour in svg_contours(svg_path(tag, a), matrix, inspection):
                inspection.add(contour, name or f"SVG {tag}", role, stroke)
        elif tag == "use":
            reference = a.get("href") or a.get(f"{{{XLINK}}}href", "")
            ident = reference[1:] if reference.startswith("#") else ""
            if not ident or ident not in ids:
                if role not in (NO_ROLE, REFERENCE):
                    raise ValueError("A labeled SVG structural reference must point to an embedded source path.")
                inspection.warn("External or unresolved SVG references are kept in the original file only.")
                return
            if ident in active:
                raise ValueError("The SVG contains a drawing reference loop.")
            translation = Affine(e=svg_user_length(a, "x"), f=svg_user_length(a, "y"))
            visit(ids[ident], matrix @ translation, role, name, style, hidden, active | {ident}, depth + 1)
        elif tag in ("g", "a") or element is root:
            for item in element:
                visit(item, matrix, role, name, style, hidden, active, depth + 1)
        elif tag in SVG_SOURCE_ART:
            if tag in ("symbol", "svg", "switch") and role not in (NO_ROLE, REFERENCE):
                raise ValueError("Expand labeled SVG symbols and nested viewports to paths before importing.")
            inspection.warn("SVG text, images, symbols and nested viewports are kept in the original file only.")

    visit(root, transform, NO_ROLE, "", {}, False, set(), 0)
    trim, bleed = svg_print_boxes(root, width, height, inspection)
    checked = inkscape_inspect(root, inspection, environment) if inspection.paths else False
    return {"format": "svg", "width": width, "height": height, "trim": trim, "bleed": bleed,
            "page_count": 1, "page_index": 0, "units_explicit": explicit, "inkscape_checked": checked}


def rect(x, y, width, height):
    return {"x": x, "y": y, "width": width, "height": height}


def pdf_inherited(obj, key):
    for _ in range(MAX_DEPTH):
        if key in obj:
            return obj[key]
        obj = obj.get("/Parent")
        if obj is None:
            return None
    raise ValueError("The PDF has an invalid page tree.")


def pdf_canvas(page):
    media_box = tuple(map(float, page.mediabox))
    x, y, x1, y1 = media_box
    w, h = x1 - x, y1 - y
    unit = float(page.obj.get("/UserUnit", 1))
    rotation = float(pdf_inherited(page.obj, "/Rotate") or 0) % 360
    if not all(map(math.isfinite, (*media_box, unit))) or min(w, h, unit) <= 0:
        raise ValueError("The PDF contains invalid media dimensions.")
    matrices = {0: Affine(1, 0, 0, -1, 0, h), 90: Affine(0, 1, 1, 0),
                180: Affine(-1, 0, 0, 1, w, 0), 270: Affine(0, -1, -1, 0, h, w)}
    if rotation not in matrices:
        raise ValueError("The PDF page rotation must be a multiple of 90 degrees.")
    transform = Affine(a=unit, d=unit) @ matrices[rotation] @ Affine(e=-x, f=-y)
    dimensions = (h * unit, w * unit) if rotation in (90, 270) else (w * unit, h * unit)
    return dimensions, transform


def pdf_optional_box(page, matrix, name):
    box = page.obj.get(name)
    if box is None:
        return None
    if len(box) != 4:
        raise ValueError("The PDF contains an invalid trim or bleed box.")
    x0, y0, x1, y1 = map(float, box)
    a, b = matrix.point(x0, y0), matrix.point(x1, y1)
    if x0 >= x1 or y0 >= y1:
        raise ValueError("The PDF contains an empty trim or bleed box.")
    return rect(min(a[0], b[0]), min(a[1], b[1]), abs(a[0] - b[0]), abs(a[1] - b[1]))


def inspect_ai_private(pdf, page, inspection):
    import pikepdf

    marker = b"%AI24_ZStandard_Data"
    candidates = [page.obj, pdf.Root]
    if page.obj.objgen != pdf.pages[0].obj.objgen:
        candidates.append(pdf.pages[0].obj)
    for candidate in candidates:
        piece = candidate.get("/PieceInfo")
        data = piece.get("/Illustrator") if piece is not None else None
        private = data.get("/Private") if data is not None else None
        if not isinstance(private, pikepdf.Dictionary):
            continue
        for prefix in ("/AIPrivateData", "/AIPDFPrivateData"):
            stream = private.get(prefix + "1")
            if not isinstance(stream, pikepdf.Stream):
                continue
            raw = stream.read_raw_bytes()
            if str(stream.get("/Filter")) == "/FlateDecode":
                try:
                    raw = zlib.decompressobj().decompress(raw, 64 * 1024)
                except zlib.error:
                    inspection.warn("The Illustrator private stream could not be inspected.")
                    return "private_stream_unreadable"
            if raw.startswith(marker):
                import zstandard
                offset = raw.find(b"\x28\xb5\x2f\xfd", len(marker), len(marker) + 16)
                try:
                    if offset < 0:
                        raise ValueError("Invalid frame header")
                    frame = raw[offset:]
                    info = zstandard.get_frame_parameters(frame)
                    if info.window_size > 64 * 1024 * 1024:
                        raise ValueError("Oversized frame window")
                    # Inspect a small prefix of the private stream. The page rendition is the
                    # only geometry input and the complete native source is retained separately.
                    with zstandard.ZstdDecompressor().stream_reader(frame) as reader:
                        if not reader.read(64):
                            raise ValueError("Empty frame")
                    return "zstandard"
                except (zstandard.ZstdError, ValueError):
                    inspection.warn("The Illustrator Zstandard private stream could not be inspected.")
                    return "private_stream_unreadable"
            return "private_stream"
    return None


@dataclass
class GraphicsState:
    matrix: Affine
    width: float = 1
    stroke_role: str = NO_ROLE
    fill_role: str = NO_ROLE
    clipped: bool = False


def pdf_resource(resources, kind, key):
    group = resources.get(kind) if resources is not None else None
    return group.get(str(key)) if group is not None else None


def pdf_spot_role(resources, name):
    import pikepdf

    space = pdf_resource(resources, "/ColorSpace", name)
    if not isinstance(space, pikepdf.Array) or len(space) < 2:
        return NO_ROLE
    family = str(space[0])
    if family == "/Separation":
        return classify(str(space[1])) or NO_ROLE
    if family == "/DeviceN":
        roles = {classify(str(ink)) for ink in space[1]} - {None}
        return roles.pop() if len(roles) == 1 else NO_ROLE
    return NO_ROLE


class PDFPaths:
    def __init__(self, inspection):
        self.inspection = inspection
        self.operations = 0

    def draw(self, content, resources, state, label="", stack=()):
        import pikepdf

        if len(stack) >= MAX_DEPTH:
            raise ValueError("The PDF has too many nested drawing groups.")
        states, labels, contours = [], [label], []
        current, current_xy = None, None
        clip_next = False
        operators = ("q Q cm w CS cs G g RG rg K k m l c v y h re S s f F f* B B* b b* n W W* "
                     "BMC BDC EMC Do Tj TJ ' \" BI ID EI sh")
        for operands, operator in pikepdf.parse_content_stream(content, operators=operators):
            self.operations += 1
            if self.operations > MAX_PDF_OPERATORS:
                raise ValueError("The PDF page contains too many graphics instructions.")
            op = str(operator)
            if op == "q":
                states.append(replace(state))
            elif op == "Q":
                if not states:
                    raise ValueError("The PDF page has an unbalanced graphics state.")
                state = states.pop()
            elif op == "cm":
                state.matrix = state.matrix @ Affine(*map(float, operands))
            elif op == "w":
                state.width = float(operands[0])
            elif op == "CS":
                state.stroke_role = pdf_spot_role(resources, operands[0])
            elif op == "cs":
                state.fill_role = pdf_spot_role(resources, operands[0])
            elif op in ("G", "RG", "K"):
                state.stroke_role = NO_ROLE
            elif op in ("g", "rg", "k"):
                state.fill_role = NO_ROLE
            elif op in ("BMC", "BDC"):
                name = labels[-1]
                if len(operands) == 2 and str(operands[0]) == "/OC":
                    prop = operands[1]
                    if isinstance(prop, pikepdf.Name):
                        prop = pdf_resource(resources, "/Properties", prop)
                    if isinstance(prop, pikepdf.Dictionary):
                        name = str(prop.get("/Name", "")) or name
                labels.append(name)
            elif op == "EMC":
                if len(labels) > 1:
                    labels.pop()
            elif op in ("m", "l", "c", "v", "y", "h", "re"):
                def plotted(offset):
                    return state.matrix.point(float(operands[offset]), float(operands[offset + 1]))

                if op == "m":
                    current_xy = plotted(0)
                    current = Contour(current_xy)
                    contours.append(current)
                elif op == "re":
                    x, y, w, h = map(float, operands)
                    current_xy = state.matrix.point(x, y)
                    current = Contour(current_xy)
                    for a, b in ((x + w, y), (x + w, y + h), (x, y + h)):
                        current.line(state.matrix.point(a, b))
                    current.close()
                    contours.append(current)
                elif current is None:
                    raise ValueError("A PDF path has no starting coordinate.")
                elif op == "h":
                    current.close()
                    point = current.anchors[0]["point"]
                    current_xy = (point["x"], point["y"])
                else:
                    if current.closed:
                        current = Contour(current_xy)
                        contours.append(current)
                    if op == "l":
                        current_xy = plotted(0)
                        current.line(current_xy)
                    else:
                        end = plotted(4 if op == "c" else 2)
                        first = current_xy if op == "v" else plotted(0)
                        second = end if op == "y" else plotted(2 if op == "c" else 0)
                        current.curve(first, second, end)
                        current_xy = end
            elif op in ("W", "W*"):
                clip_next = True
            elif op in ("S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n"):
                if op in ("s", "b", "b*") and current is not None:
                    current.close()
                if op != "n":
                    self.paint(contours, labels[-1], state, op)
                state.clipped = state.clipped or clip_next
                contours, current, current_xy, clip_next = [], None, None, False
            elif op == "Do":
                obj = pdf_resource(resources, "/XObject", operands[0])
                if obj is None:
                    self.inspection.warn("A PDF drawing resource was unresolved and remains in the original file only.")
                elif str(obj.get("/Subtype")) == "/Form":
                    if obj.objgen in stack:
                        raise ValueError("The PDF contains a drawing reference loop.")
                    form_matrix = Affine(*map(float, obj.get("/Matrix", [1, 0, 0, 1, 0, 0])))
                    optional = obj.get("/OC")
                    form_name = str(optional.get("/Name", "")) if isinstance(optional, pikepdf.Dictionary) else ""
                    self.draw(obj, obj.get("/Resources", resources), replace(state, matrix=state.matrix @ form_matrix),
                              form_name or labels[-1], (*stack, obj.objgen))
                else:
                    self.inspection.warn("PDF images, text and shaded artwork are kept in the original file only.")
            elif op in ("Tj", "TJ", "'", '"', "INLINE IMAGE", "sh"):
                self.inspection.warn("PDF images, text and shaded artwork are kept in the original file only.")

    def paint(self, contours, name, state, op):
        stroke = op in ("S", "s", "B", "B*", "b", "b*")
        fill = op not in ("S", "s")
        roles = {layer_role(name, NO_ROLE)}
        if stroke:
            roles.add(state.stroke_role)
        if fill:
            roles.add(state.fill_role)
        roles.discard(NO_ROLE)
        if len(roles) > 1:
            self.inspection.warn("Some PDF spot ink names and layer names disagree. Review the unclassified paths.")
        role = next(iter(roles)) if len(roles) == 1 else NO_ROLE
        if state.clipped:
            self.inspection.warn("PDF clip effects are source-only. The editor shows unclipped structural centerlines.")
        for contour in contours:
            if fill and not stroke:
                contour.close()
            self.inspection.add(contour, name or (role.title() if role != NO_ROLE else "PDF vector path"),
                                role, state.width * state.matrix.stroke_scale if stroke else 0)


def inspect_pdf(data, suffix, page_index, inspection):
    import pikepdf

    if b"%PDF-" not in data[:1024]:
        if suffix == ".ai":
            raise ValueError("Save the Illustrator file with Create PDF Compatible File enabled or export a vector PDF or SVG.")
        raise ValueError("Choose a valid PDF dieline.")
    try:
        with pikepdf.open(BytesIO(data), attempt_recovery=False) as pdf:
            if not 0 <= page_index < len(pdf.pages):
                raise ValueError("The requested PDF page does not exist.")
            page = pdf.pages[page_index]
            (width, height), matrix = pdf_canvas(page)
            trim = pdf_optional_box(page, matrix, "/TrimBox")
            bleed = pdf_optional_box(page, matrix, "/BleedBox")
            private = inspect_ai_private(pdf, page, inspection)
            if suffix == ".ai" or private:
                inspection.warn("Imported vector paths from the PDF rendition. Illustrator private objects and native round trips were not imported or verified.")
            if len(pdf.pages) > 1:
                inspection.warn(f"Imported page {page_index + 1} of {len(pdf.pages)}. The original retains all pages.")
            if page.obj.get("/Annots"):
                inspection.warn("PDF annotations are kept in the original file only.")
            PDFPaths(inspection).draw(page, pdf_inherited(page.obj, "/Resources"), GraphicsState(matrix))
            return {"format": "pdf_compatible_ai" if suffix == ".ai" else "pdf", "width": width, "height": height,
                    "trim": trim, "bleed": bleed, "page_count": len(pdf.pages), "page_index": page_index,
                    "units_explicit": True, "inkscape_checked": False, "illustrator_private": private}
    except pikepdf.PasswordError as error:
        raise ValueError("Unlock the PDF or Illustrator dieline before importing.") from error
    except pikepdf.PdfError as error:
        raise ValueError("The PDF rendition could not be read. Export a fresh vector PDF or SVG from the original.") from error


def inspect_dieline(path, page_index=0, *, environment=None):
    path = Path(path)
    suffix = path.suffix.lower()
    if suffix not in (".svg", ".pdf", ".ai"):
        raise ValueError("Choose an AI, PDF or SVG dieline.")
    with path.open("rb") as handle:
        data = handle.read(MAX_SOURCE + 1)
    if not data or len(data) > MAX_SOURCE:
        raise ValueError("Choose a nonempty dieline no larger than 100 MB.")
    inspection = Inspection()
    if suffix == ".svg":
        from defusedxml.common import DefusedXmlException
        try:
            result = inspect_svg(data, page_index, inspection, environment)
        except (ET.ParseError, DefusedXmlException, IndexError, AssertionError) as error:
            raise ValueError("The SVG is malformed or contains unsupported XML declarations.") from error
    else:
        result = inspect_pdf(data, suffix, page_index, inspection)
    if not all(math.isfinite(result[key]) and 1 <= result[key] <= 100_000 for key in ("width", "height")):
        raise ValueError("The dieline page is outside Magdobe's supported dimensions.")
    if not inspection.paths:
        raise ValueError("This page contains no importable dieline paths. Export the structural layers as vector PDF or SVG.")
    if any(path["role"] == NO_ROLE for path in inspection.paths):
        inspection.warn("Some paths have no recognized structural label. Review the locked unclassified paths before production.")
    result.update(sha256=sha256(data).hexdigest(), warnings=inspection.warnings, paths=inspection.paths)
    return result
