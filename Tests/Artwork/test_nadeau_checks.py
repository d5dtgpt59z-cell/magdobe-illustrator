import hashlib
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Resources" / "Artwork"))
from nadeau_checks import MM_PER_POINT, run

try:
    import pikepdf
    import pymupdf
    import reportlab
    import zxingcpp
    from PIL import Image, ImageCms
except ImportError:
    pikepdf = None


@unittest.skipIf(pikepdf is None, "NADEAU production check dependencies are required")
class NadeauCheckTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name)

    def make_proof(self, name, rgb=False, inches=1, colors=True):
        path = self.path / name
        with pikepdf.Pdf.new() as doc:
            page = doc.add_blank_page(page_size=(216 * inches, 144 * inches))
            if colors:
                form = doc.make_stream(b"q 0.8 0.3 0.2 rg 0 0 12 9 re f Q" if rgb else
                                       b"q 0.4 0.2 0 0 k 0 0 12 9 re f Q")
                form.Type = pikepdf.Name.XObject
                form.Subtype = pikepdf.Name.Form
                form.BBox = pikepdf.Array([0, 0, 12, 9])
                page.obj.Resources = pikepdf.Dictionary(XObject=pikepdf.Dictionary(Product=form))
            page.Contents = doc.make_stream((b"1 0 0 rg " if not rgb else b"0.1 0.2 0.3 rg ")
                                            + b"q 0 0 0 1 k 20 20 50 70 re f Q "
                                            + (b"q 4 0 0 4 100 25 cm /Product Do Q" if colors else b""))
            page.obj.TrimBox = pikepdf.Array(i * inches for i in (9, 9, 207, 135))
            page.obj.BleedBox = pikepdf.Array(i * inches for i in (0, 0, 216, 144))
            doc.save(path)
        return path

    def options(self, color="cmyk", multiplier=1):
        return {"trim_width_mm": 198 * MM_PER_POINT * multiplier,
                "trim_height_mm": 126 * MM_PER_POINT * multiplier,
                "bleed_mm": 9 * MM_PER_POINT * multiplier, "color_policy": color}

    def test_cmyk_policy_reads_used_colors_in_nested_forms_and_measures_raw_boxes(self):
        proof = self.make_proof("proof.pdf")
        original = proof.read_bytes()
        report = run(self.path, {"operation": "preflight", "path": str(proof),
                                 "expected": self.options()})
        page = report["pages"][0]
        self.assertAlmostEqual(page["trim_width_mm"], 69.85)
        self.assertAlmostEqual(page["trim_height_mm"], 44.45)
        self.assertEqual(page["bleed_mm"], [3.175, 3.175, 3.175, 3.175])
        self.assertEqual(page["color_spaces"], ["DeviceCMYK"])
        self.assertFalse(any(item["severity"] == "error" for item in report["findings"]))
        self.assertTrue(any("No embedded CMYK output intent" in item["message"] for item in report["findings"]))
        self.assertEqual(proof.read_bytes(), original)

    def test_rgb_color_policy_mismatch_and_dimension_shift_reaches_findings(self):
        proof = self.make_proof("proof.pdf", rgb=True, inches=2)
        report = run(self.path, {"operation": "preflight", "path": str(proof),
                                 "expected": self.options()})
        errors = [item["message"] for item in report["findings"] if item["severity"] == "error"]
        self.assertTrue(any("DeviceRGB" in message for message in errors))
        self.assertTrue(any("trim measures" in message for message in errors))
        self.assertTrue(any("bleed edges" in message for message in errors))

    def test_pdf_user_unit_and_icc_output_intent_are_reported(self):
        proof = self.make_proof("proof.pdf")
        scaled = self.path / "scaled.pdf"
        profile_data = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
        with pikepdf.open(proof) as doc:
            doc.pages[0].obj.UserUnit = 2
            profile = doc.make_stream(profile_data)
            profile.N = 3
            doc.Root.OutputIntents = pikepdf.Array([
                pikepdf.Dictionary(OutputConditionIdentifier="RGB fixture", DestOutputProfile=profile)
            ])
            doc.save(scaled)
        expected = {**self.options("review_rgb", multiplier=2),
                    "icc_sha256": hashlib.sha256(profile_data).hexdigest().upper(),
                    "output_condition_identifier": "RGB fixture"}
        request = {"operation": "preflight", "path": str(scaled), "expected": expected}
        report = run(self.path, request)
        self.assertEqual(report["pages"][0]["output_intents"], ["RGB fixture (ICCBased RGB)"])
        self.assertEqual([result["severity"] for result in report["findings"]], ["info"])
        expected["output_condition_identifier"] = "Different output"
        wrong_profile = run(self.path, request)
        self.assertEqual([result["severity"] for result in wrong_profile["findings"]], ["error"])

    def test_missing_and_malformed_output_profile_cannot_satisfy_selected_icc(self):
        proof = self.make_proof("proof.pdf")
        malformed = self.path / "malformed.pdf"
        with pikepdf.open(proof) as doc:
            profile = doc.make_stream(b"CMYK")
            profile.N = 4
            doc.Root.OutputIntents = pikepdf.Array([
                pikepdf.Dictionary(OutputConditionIdentifier="Bad fixture", DestOutputProfile=profile)
            ])
            doc.save(malformed)
        expected = {**self.options(), "icc_sha256": hashlib.sha256(b"CMYK").hexdigest()}
        report = run(self.path, {"operation": "preflight", "path": str(malformed), "expected": expected})
        self.assertEqual(report["pages"][0]["output_intents"], ["Bad fixture (Invalid ICC profile)"])
        self.assertIn("error", [result["severity"] for result in report["findings"]])

    def test_four_named_comparisons_keep_vectors_and_relative_artwork_scale(self):
        names = ["Small & Ready", "Moyen", "Large", "<XL>"]
        inputs = [self.make_proof(f"{index}.pdf", inches=2 if index == 0 else 1) for index in range(4)]
        originals = [path.read_bytes() for path in inputs]
        result = run(self.path, {"operation": "comparison",
                                 "variants": [{"name": name, "path": str(path)}
                                              for name, path in zip(names, inputs)]})
        with pymupdf.open(result["path"]) as doc:
            self.assertEqual(len(doc), 1)
            page = doc[0]
            text = page.get_text()
            for name in names:
                self.assertIn(name, text)
            self.assertIn("common scale", text)
            self.assertFalse(page.get_images())
            fills = [item for item in page.get_drawings() if item["fill"] is not None]
            proof_rects = [item["rect"] for item in fills if item["rect"].width > 20 and item["rect"].height > 20]
            self.assertGreaterEqual(len(proof_rects), 4)
            self.assertLess(page.search_for(names[0])[0].x0, page.search_for(names[1])[0].x0)
        self.assertEqual([path.read_bytes() for path in inputs], originals)

    def coded_pdf(self):
        from reportlab.graphics import renderPDF
        from reportlab.graphics.barcode import createBarcodeDrawing
        from reportlab.pdfgen import canvas

        path = self.path / "code-proof.pdf"
        proof = canvas.Canvas(str(path), pagesize=(420, 245))
        renderPDF.draw(createBarcodeDrawing("Code128", value="NADEAU-MANGO-138",
                                            barWidth=1.05, barHeight=48), proof, 32, 160)
        renderPDF.draw(createBarcodeDrawing("QR", value="https://example.com/carton?sku=138",
                                            width=108, height=108), proof, 252, 30)
        proof.save()
        return path

    def test_barcode_and_qr_decode_from_pdf_and_png_with_actual_payload_matching(self):
        path = self.coded_pdf()
        image = self.path / "scan.png"
        with pymupdf.open(path) as doc:
            doc[0].get_pixmap(dpi=250).save(image)
        for file in (path, image):
            with self.subTest(file=file.name):
                original = file.read_bytes()
                result = run(self.path, {"operation": "decode", "path": str(file),
                                         "expected": ["NADEAU-MANGO-138", "MISSING"]})
                codes = {code["text"]: code for code in result["codes"]}
                self.assertTrue(codes["NADEAU-MANGO-138"]["matches_expected"])
                self.assertIn("128", codes["NADEAU-MANGO-138"]["format"])
                qr = codes["https://example.com/carton?sku=138"]
                self.assertIn("QR", qr["format"])
                self.assertFalse(qr["matches_expected"])
                self.assertEqual(qr["page"], 1)
                self.assertTrue(any(item["severity"] == "error" for item in result["findings"]))
                self.assertTrue(any("Formal print-quality grading" in item["message"] for item in result["findings"]))
                self.assertEqual(file.read_bytes(), original)

    def test_blank_transparent_input_is_not_a_successful_decode(self):
        image = self.path / "empty.png"
        Image.new("RGBA", (70, 100)).save(image)
        result = run(self.path, {"operation": "decode", "path": str(image)})
        self.assertFalse(result["codes"])
        self.assertTrue(any(item["severity"] == "warning" for item in result["findings"]))


if __name__ == "__main__":
    unittest.main()
