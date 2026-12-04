"""Structural import regression tests for NADEAU."""
from hashlib import sha256
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Resources" / "Artwork"))

try:
    import pikepdf
    import zstandard
    from nadeau_intake import POINTS_PER_MM, inspect_dieline
except ImportError:
    pikepdf = None


@unittest.skipIf(pikepdf is None, "NADEAU intake dependencies are required")
class NadeauIntakeTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name)

    def svg(self, contents, frame='width="100mm" height="60mm" viewBox="0 0 100 60"'):
        path = self.path / "net.svg"
        path.write_text(f'<svg xmlns="http://www.w3.org/2000/svg" {frame}>{contents}</svg>')
        return path

    def test_svg_preserves_cubic_control_points_and_separate_compound_subpaths(self):
        source = self.svg("""
            <g xmlns:inkscape="http://www.inkscape.org/namespaces/inkscape" inkscape:label="CutContour"
               transform="translate(10 20) scale(2)">
              <path d="M 0 0 C 1 2 3 4 5 6 L 10 0 Z m 0 0 3 1"/>
            </g>
            <g id="crease"><line x1="20" x2="20" y1="2" y2="55"/></g>
            <g id="glue flap"><polygon points="1,4 2,4 2,50 1,50"/></g>
            <g data-production-role="bleed"><rect x="1" y="2" width="98" height="56"/></g>
            <g data-production-role="dimensions"><line x1="2" x2="98" y1="2" y2="2"/></g>
            <path stroke="#ff0000" d="M 1 1 L 3 3"/>
        """)
        digest = sha256(source.read_bytes()).hexdigest()
        result = inspect_dieline(source)
        self.assertEqual(result["sha256"], digest)
        self.assertEqual(sha256(source.read_bytes()).hexdigest(), digest)
        self.assertTrue(result["units_explicit"])
        self.assertAlmostEqual(result["width"], 100 * POINTS_PER_MM)
        self.assertIsNone(result["trim"])
        self.assertIsNone(result["bleed"])
        cut, independent, crease, glue, bleed, reference, ambiguous = result["paths"]
        self.assertEqual([path["role"] for path in result["paths"]],
                         ["cut", "cut", "crease", "glue", "bleed", "reference", "unclassified"])
        self.assertTrue(cut["closed"])
        self.assertFalse(independent["closed"])
        self.assertTrue(glue["closed"])
        self.assertTrue(bleed["closed"])
        self.assertAlmostEqual(cut["anchors"][0]["outgoing"]["x"], 12 * POINTS_PER_MM)
        self.assertAlmostEqual(cut["anchors"][1]["incoming"]["y"], 28 * POINTS_PER_MM)
        self.assertEqual(independent["anchors"][0]["point"], cut["anchors"][0]["point"])
        self.assertAlmostEqual(independent["anchors"][1]["point"]["x"], 16 * POINTS_PER_MM)
        self.assertTrue(any("unclassified" in warning for warning in result["warnings"]))

    def test_svg_viewbox_scale_local_use_and_explicit_production_metadata(self):
        source = self.svg("""
            <metadata id="magdobe-production-job">{"trim_width_mm": 96, "trim_height_mm": 56, "bleed_mm": 2}</metadata>
            <defs><path id="reference-line" d="M 0 0 L 0 10"/></defs>
            <g data-production-role="crease"><use href="#reference-line" x="5" y="7"/></g>
        """, 'width="100mm" height="60mm" viewBox="10 15 50 30"')
        result = inspect_dieline(source)
        self.assertAlmostEqual(result["trim"]["x"], 2 * POINTS_PER_MM)
        self.assertAlmostEqual(result["trim"]["width"], 96 * POINTS_PER_MM)
        self.assertAlmostEqual(result["bleed"]["height"], 60 * POINTS_PER_MM)
        self.assertEqual(len(result["paths"]), 1)
        shape = result["paths"][0]
        self.assertEqual(shape["role"], "crease")
        self.assertAlmostEqual(shape["anchors"][0]["point"]["x"], -10 * POINTS_PER_MM)

    def test_svg_css_pixel_assumption_and_arc_conversion_are_reported(self):
        source = self.svg('<circle id="cut" cx="30" cy="30" r="10"/>', 'width="96px" height="96px"')
        result = inspect_dieline(source)
        self.assertEqual(result["width"], 72)
        self.assertFalse(result["units_explicit"])
        self.assertTrue(result["paths"][0]["closed"])
        self.assertTrue(any("approximations" in warning for warning in result["warnings"]))

    def test_active_svg_xml_entities_are_refused(self):
        source = self.path / "entity.svg"
        source.write_text('''<!DOCTYPE svg [<!ENTITY external SYSTEM "file:///tmp/example">]>
                            <svg xmlns="http://www.w3.org/2000/svg" width="100" height="100">
                            <title>&external;</title><path d="M0 0L10 10"/></svg>''')
        with self.assertRaisesRegex(ValueError, "unsupported XML"):
            inspect_dieline(source)

    def test_svg_stylesheet_geometry_is_refused(self):
        source = self.svg('<style>.p { transform: scale(2); }</style><path class="p" d="M 0 0 L 10 10"/>')
        with self.assertRaisesRegex(ValueError, "Flatten SVG"):
            inspect_dieline(source)

    def test_svg_invalid_path_is_refused(self):
        source = self.svg('<path d="M 0 0 R 10 10"/>')
        with self.assertRaisesRegex(ValueError, "unsupported command"):
            inspect_dieline(source)

    def pdf(self, path, ai=False):
        with pikepdf.Pdf.new() as pdf:
            page1 = pdf.add_blank_page(page_size=(200, 100))
            page1.obj.MediaBox = pikepdf.Array([10, 20, 210, 120])
            page1.obj.TrimBox = pikepdf.Array([20, 30, 200, 110])
            page1.obj.BleedBox = pikepdf.Array([15, 25, 205, 115])
            page1.obj.UserUnit = 2
            page1.obj.Rotate = 90
            fold = pdf.make_indirect(pikepdf.Dictionary(Type=pikepdf.Name.OCG, Name="Folds"))
            cut_ink = pikepdf.Array([pikepdf.Name.Separation, pikepdf.Name.CutContour, pikepdf.Name.DeviceGray,
                                     pikepdf.Dictionary(FunctionType=2, Domain=pikepdf.Array([0, 1]),
                                                        C0=pikepdf.Array([1]), C1=pikepdf.Array([0]), N=1)])
            form = pdf.make_stream(b"/OC /FrozenFold BDC 3 4 m 5 9 l S EMC")
            form.Type = pikepdf.Name.XObject
            form.Subtype = pikepdf.Name.Form
            form.BBox = pikepdf.Array([0, 0, 200, 100])
            form.Matrix = pikepdf.Array([1, 0, 0, 1, 30, 40])
            form.Resources = pikepdf.Dictionary(Properties=pikepdf.Dictionary(FrozenFold=fold))
            page1.obj.Resources = pikepdf.Dictionary(
                XObject=pikepdf.Dictionary(FoldForm=form),
                ColorSpace=pikepdf.Dictionary(KnifeInk=cut_ink),
            )
            page1.Contents = pdf.make_stream(
                b"/KnifeInk CS 1 SCN 20 30 m 23 31 25 32 40 45 c 50 30 l h S "
                b"0 G 30 40 m 40 40 l S q 1 0 0 1 2 3 cm /FoldForm Do Q"
            )
            page2 = pdf.add_blank_page(page_size=(300, 150))
            page2.Contents = pdf.make_stream(b"20 20 100 100 re S")
            if ai:
                payload = b"%AI24_ZStandard_Data" + zstandard.ZstdCompressor().compress(b"% Illustrator private fixture")
                page1.obj.PieceInfo = pikepdf.Dictionary(
                    Illustrator=pikepdf.Dictionary(Private=pikepdf.Dictionary(AIPrivateData1=pdf.make_stream(payload))),
                )
            pdf.save(path)

    def test_pdf_spot_layer_form_and_page_matrix_resolve_in_physical_points(self):
        source = self.path / "structural.pdf"
        self.pdf(source)
        result = inspect_dieline(source)
        self.assertEqual((result["width"], result["height"]), (200, 400))
        self.assertEqual(result["trim"], {"x": 20, "y": 20, "width": 160, "height": 360})
        self.assertEqual(result["bleed"], {"x": 10, "y": 10, "width": 180, "height": 380})
        self.assertEqual(result["page_count"], 2)
        self.assertEqual([path["role"] for path in result["paths"]], ["cut", "unclassified", "crease"])
        first = result["paths"][0]
        self.assertTrue(first["closed"])
        self.assertEqual(first["anchors"][0]["point"], {"x": 20, "y": 20})
        self.assertEqual(first["anchors"][0]["outgoing"], {"x": 22, "y": 26})
        self.assertEqual(first["anchors"][1]["incoming"], {"x": 24, "y": 30})
        self.assertEqual(result["paths"][2]["anchors"][0]["point"], {"x": 54, "y": 50})
        next_page = inspect_dieline(source, 1)
        self.assertEqual(next_page["page_index"], 1)
        self.assertEqual(next_page["width"], 300)
        self.assertIsNone(next_page["trim"])
        with self.assertRaisesRegex(ValueError, "does not exist"):
            inspect_dieline(source, 2)

    def test_ai_pdf_compatible_page_and_zstandard_private_stream(self):
        source = self.path / "net.ai"
        self.pdf(source, ai=True)
        result = inspect_dieline(source)
        self.assertEqual(result["format"], "pdf_compatible_ai")
        self.assertEqual(result["illustrator_private"], "zstandard")
        self.assertTrue(any("native round trips" in warning for warning in result["warnings"]))

    def test_ai_without_pdf_rendition_requires_compatible_export(self):
        source = self.path / "native-only.ai"
        source.write_bytes(b"%!PS-Adobe-3.0\n%Illustrator")
        with self.assertRaisesRegex(ValueError, "Create PDF Compatible File"):
            inspect_dieline(source)


if __name__ == "__main__":
    unittest.main()
