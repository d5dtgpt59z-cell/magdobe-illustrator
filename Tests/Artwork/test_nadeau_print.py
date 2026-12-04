"""Real mixed-artwork CMYK integration with the pinned PressCheck and Ghostscript."""
import hashlib
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "Resources/Artwork"),
                os.environ.get("MAGDOBE_PRESSCHECK_BACKEND", str(ROOT / ".build/presscheck-source/backend"))]
GHOSTSCRIPT = Path(os.environ.get("MAGDOBE_GHOSTSCRIPT", ROOT / ".build/portable-ghostscript-arm64/bin/gs")).resolve()
ICC = Path(os.environ.get("MAGDOBE_TEST_CMYK_ICC",
                          ROOT / ".build/ghostscript-10.08.0-arm64/ghostscript-10.08.0/iccprofiles/default_cmyk.icc")).resolve()

try:
    import pikepdf
    import pymupdf
    from PIL import Image, ImageDraw
    from reportlab.lib.utils import ImageReader
    from reportlab.pdfgen import canvas
    from presscheck import production_pdf
except ImportError:
    production_pdf = None

from nadeau_checks import MM_PER_POINT
from nadeau_print import compare_clipping, compare_content, compare_paths, run


class NadeauPathTests(unittest.TestCase):
    def test_fills_accept_implicit_closure_and_exact_point_curves_only(self):
        a, b, c = (10, 10), (30, 10), (20, 25)
        lines = [("l", a, b), ("l", b, c), ("l", c, a)]
        first = {"items": lines, "rect": (10, 10, 30, 25), "closePath": False, "even_odd": False}
        point_curve = ("c", b, b, b, b)
        explicit = {**first, "items": [lines[0], point_curve, *lines[1:]], "closePath": True}
        compare_paths([("f", first)], [("f", explicit)])
        with self.assertRaisesRegex(ValueError, "changed or reordered"):
            compare_paths([("s", first)], [("s", explicit)])
        nonzero = ("c", b, (30, 10.001), b, b)
        explicit["items"] = [lines[0], nonzero, *lines[1:]]
        with self.assertRaisesRegex(ValueError, "changed or reordered"):
            compare_paths([("f", first)], [("f", explicit)])

    def test_filled_type_retains_directed_rectangles_and_closures(self):
        outer = [(0, 10), (0, 0), (10, 0), (10, 10), (0, 10)]
        inner = [(2, 2), (2, 8), (8, 8), (8, 2), (2, 2)]
        triangle = [(20, 10), (23, 0), (25, 10), (20, 10)]
        items = [("l", a, b) for outline in (outer, inner, triangle) for a, b in zip(outline, outline[1:])]
        a = {"items": items, "rect": (0, 0, 25, 10), "even_odd": False}
        b = {**a, "items": [("re", (0, 0, 10, 10), -1), ("re", (2, 2, 8, 8), 1), *items[8:-1]]}
        compare_paths([("f", a)], [("f", b)])
        # Winding reversal would remove the inner hole for nonzero filling.
        b["items"][1] = ("re", (2, 2, 8, 8), -1)
        with self.assertRaisesRegex(ValueError, "changed or reordered"):
            compare_paths([("f", a)], [("f", b)])


@unittest.skipUnless(production_pdf and GHOSTSCRIPT.is_file() and ICC.is_file(),
                     "Requires the pinned PressCheck, bundled Ghostscript and test-only CMYK profile")
class NadeauPrintTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.source = self.folder / "draft.pdf"
        self.icc = self.folder / "printer.icc"
        shutil.copyfile(ICC, self.icc)
        self.profile = self.icc.read_bytes()
        self.profile_digest = hashlib.sha256(self.profile).hexdigest()
        self.spec = {"schema_version": 1, "workflow": "packaging", "name": "Mixed-artwork fixture",
                     "trim_width_mm": 180 * MM_PER_POINT, "trim_height_mm": 144 * MM_PER_POINT,
                     "bleed_mm": 8 * MM_PER_POINT, "safe_mm": 0, "placement": "fit_trim",
                     "bleed_intent": "full_bleed", "color_policy": "cmyk", "supplier_confirmed": False,
                     "pdf": {"schema_version": 1, "target": "cmyk_pdf",
                             "icc_profile": {"name": "TEST ONLY", "sha256": self.profile_digest},
                             "output_condition_identifier": "NADEAU test", "output_condition": "Fixture only",
                             "registry_name": "", "rendering_intent": "relative_colorimetric",
                             "black_point_compensation": True, "black_policy": "icc", "text_mode": "outlines"}}
        self.request = {"operation": "press_pdf", "path": str(self.source),
                        "icc_path": str(self.icc), "spec": self.spec}
        self.draw_draft()

    def draw_draft(self, glue_knockout_x=None):
        image = Image.new("RGBA", (97, 73), (10, 20, 45, 0))
        paint = ImageDraw.Draw(image)
        paint.rectangle((7, 8, 49, 70), fill=(242, 95, 30, 153))
        paint.ellipse((29, 14, 66, 62), fill=(0, 191, 163, 240))
        temporary = self.folder / "mock-editor.pdf"
        draft = canvas.Canvas(str(temporary), pagesize=(196, 160))
        if glue_knockout_x is not None:
            x = glue_knockout_x
            knockout = draft.beginPath()
            knockout.rect(0, 0, 196, 160)
            knockout.moveTo(x+16, 37)
            knockout.lineTo(x, 33)
            knockout.lineTo(x, 12)
            knockout.lineTo(x+16, 8)
            knockout.close()
            draft.clipPath(knockout, stroke=0, fill=0, fillMode=0)
        draft.setFillColorRGB(.17, .38, .76)
        draft.rect(8, 8, 180, 144, fill=1, stroke=0)
        draft.drawImage(ImageReader(image), 33, 54, 97, 73, mask="auto")
        draft.setFillColorRGB(.8, .15, .38)
        draft.setStrokeColorRGB(.3, .2, .1)
        draft.setFillAlpha(.64)
        draft.circle(152, 68, 23, fill=1, stroke=1)
        draft.save()
        with pikepdf.open(temporary) as pdf:
            pdf.pages[0].obj.TrimBox = pikepdf.Array([8, 8, 188, 152])
            pdf.pages[0].obj.BleedBox = pikepdf.Array([0, 0, 196, 160])
            pdf.save(self.source)

    def successful_conversion(self):
        return run(self.folder, self.request, GHOSTSCRIPT)

    def test_real_converter_retains_vector_paints_full_resolution_alpha_and_icc(self):
        original = self.source.read_bytes()
        result = self.successful_conversion()
        path = Path(result["path"])
        self.assertEqual(result["sha256"], hashlib.sha256(path.read_bytes()).hexdigest())
        self.assertEqual(result["icc_sha256"], self.profile_digest)
        self.assertEqual(result["metrics"], {"vector_paths": 3, "images": 1, "image_pixels": 97 * 73})
        self.assertEqual(result["pages"][0]["color_spaces"], ["DeviceCMYK"])
        self.assertEqual(self.source.read_bytes(), original)
        self.assertEqual(self.icc.read_bytes(), self.profile)
        with pymupdf.open(path) as proof, pikepdf.open(path) as native:
            images = proof[0].get_image_info(hashes=True, xrefs=True)
            stored = native.get_object((images[0]["xref"], 0))
            self.assertEqual((images[0]["width"], images[0]["height"]), (97, 73))
            self.assertEqual(stored.ColorSpace, pikepdf.Name.DeviceCMYK)
            self.assertIn("/SMask", stored)
            self.assertEqual(native.Root.OutputIntents[0].DestOutputProfile.read_bytes(), self.profile)
            self.assertNotIn("/GTS_PDFXVersion", native.docinfo)
            self.assertTrue(any(abs((d.get("fill_opacity") or 0) - .64) < .001 for d in proof[0].get_drawings()))

    def test_bad_profile_unequal_geometry_and_existing_output_never_publish(self):
        self.spec["pdf"]["icc_profile"]["sha256"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "SHA-256 differs"):
            self.successful_conversion()
        output = self.folder / "production.pdf"
        self.assertFalse(output.exists())
        self.spec["pdf"]["icc_profile"]["sha256"] = self.profile_digest
        self.spec["trim_width_mm"] += 1
        with self.assertRaisesRegex(ValueError, "RGB draft did not meet production checks"):
            self.successful_conversion()
        self.assertFalse(output.exists())
        output.write_bytes(b"existing destination")
        with self.assertRaisesRegex(ValueError, "already exists"):
            self.successful_conversion()
        self.assertEqual(output.read_bytes(), b"existing destination")

    def test_same_size_wrong_pixels_or_removed_alpha_fail_audit(self):
        output = Path(self.successful_conversion()["path"])
        for key in ("/Width", "/SMask", "/Pixels"):
            with self.subTest(tamper=key), pikepdf.open(output) as pdf:
                images = [item for item in pdf.pages[0].obj.Resources.XObject.values()
                          if item.get("/Subtype") == pikepdf.Name.Image
                          and item.get("/ColorSpace") == pikepdf.Name.DeviceCMYK]
                image, = images
                if key == "/Pixels":
                    image.write(bytes([0, 0, 0, 0]) * int(image.Width) * int(image.Height))
                    if "/DecodeParms" in image:
                        del image["/DecodeParms"]
                elif key == "/Width":
                    image.Width = 96
                else:
                    del image[key]
                tampered = self.folder / "tampered.pdf"
                pdf.save(tampered)
                with self.assertRaises(ValueError):
                    compare_content(self.source, tampered, self.profile, intent=1, black_point_compensation=True)

    def test_real_converter_retains_even_odd_glue_knockout(self):
        self.draw_draft(glue_knockout_x=8)
        source = self.folder / "original-glue.pdf"
        shutil.copyfile(self.source, source)
        output = Path(self.successful_conversion()["path"])
        self.draw_draft(glue_knockout_x=10)
        with pymupdf.open(self.source) as unexpected, pymupdf.open(output) as converted:
            with self.assertRaisesRegex(ValueError, "changed artwork clipping"):
                compare_clipping(unexpected[0], converted[0])
        with pymupdf.open(source) as original, pymupdf.open(output) as converted:
            compare_clipping(original[0], converted[0])


if __name__ == "__main__":
    unittest.main()
