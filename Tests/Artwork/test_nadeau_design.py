"""Bounded design plans, account/API routing and true image asset processing."""
import base64
from io import BytesIO
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

try:
    from PIL import Image, ImageCms, PngImagePlugin
except ImportError:
    Image = None

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Resources/Artwork"))
import nadeau_design
from provider_api import ProviderError


def design(layout="centered", **overrides):
    return {"name": "Clay and Moss", "palette": ["#f6eddb", "#294436", "#b94d32"],
            "layout": layout, "motif": "frame", "typography": "serif",
            "imagePrompt": "Matte ceramic planter against clear space", "rationale": "A quiet studio palette.",
            **overrides}


def reply(designs, response="Use paired earth tones with restrained graphics."):
    return json.dumps({"designs": designs, "response": response})


class NadeauDesignTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.job = Path(temporary.name).resolve()
        self.request = {"brief": "A calm autumn carton for desk planters."}
        self.four = [design(layout) for layout in ["centered", "stacked", "band", "split"]]

    def reference(self, filename, color, size=(64, 32)):
        path = self.job / filename
        Image.new("RGB", size, color).save(path)
        return path

    @unittest.skipIf(Image is None, "Pillow is required for raster references")
    def test_four_distinct_designs_reuse_existing_account_connection_and_visual_references(self):
        first = self.reference("first.png", "red")
        second = self.reference("second.png", "blue", size=(32, 64))
        self.request["references"] = [str(first), str(second)]
        before = [first.read_bytes(), second.read_bytes()]

        def account(provider, system, prompt, folder, model, codex, *, reference):
            self.assertEqual((provider, folder, model, codex), ("codex", self.job, "text-model", "/path/to/codex"))
            self.assertIn("structural geometry", system)
            data = json.loads(prompt)
            self.assertEqual(data["mode"], "brief")
            self.assertEqual(data["references"], [
                {"index": 1, "aspectRatio": 2.0, "palette": ["#FF0000"]},
                {"index": 2, "aspectRatio": 0.5, "palette": ["#0000FF"]},
            ])
            with Image.open(reference) as board:
                self.assertEqual(board.getpixel((192, 192)), (255, 0, 0))
                self.assertEqual(board.getpixel((576, 192)), (0, 0, 255))
            return "```json\n" + reply(self.four) + "\n```"

        target = nadeau_design.plan(self.request, {"provider": "codex", "model": "text-model"}, "", self.job,
                                    codex="/path/to/codex", run_cli=account)
        result = json.loads(target.read_text())
        self.assertEqual(target.name, "nadeau-design.json")
        self.assertEqual(len(result["designs"]), 4)
        self.assertEqual(result["designs"][0]["palette"], ["#F6EDDB", "#294436", "#B94D32"])
        self.assertEqual([first.read_bytes(), second.read_bytes()], before)

    def test_revision_uses_complete_current_visual_plan_and_conversation(self):
        self.request.update({"current": design(), "revision": "Try a geometric pattern.",
                             "history": [{"request": "Keep the dark green.", "response": "Kept the green."}],
                             "approvedCopy": "USER ONLY. KEEP EXACT.", "cutLines": [30, 60]})

        def account(_, system, prompt, *args):
            self.assertNotIn(self.request["approvedCopy"], prompt)
            self.assertNotIn("cutLines", prompt)
            data = json.loads(prompt)
            self.assertEqual(data["mode"], "revision")
            self.assertEqual(data["current"]["layout"], "centered")
            self.assertEqual(data["revision"], self.request["revision"])
            self.assertEqual(data["history"], self.request["history"])
            return reply([design(motif="blocks")], "Replaced the frame with blocks.")

        target = nadeau_design.plan(self.request, {"provider": "claudeCLI"}, "", self.job, run_cli=account)
        result = json.loads(target.read_text())
        self.assertEqual(len(result["designs"]), 1)
        self.assertEqual(result["designs"][0]["motif"], "blocks")
        self.assertEqual(self.request["current"]["motif"], "frame")

    def test_invalid_results_do_not_replace_previous_work(self):
        target = self.job / "nadeau-design.json"
        target.write_text("Existing result")
        injected = design(text="Invented claim", cutLines=[])
        secret = "api-key-used-for-test"
        invalid = [reply(self.four[:3]), reply([self.four[0]] * 4), reply([injected] + self.four[1:]),
                   reply([design(layout=[])] + self.four[1:]), reply(self.four, secret),
                   reply([design(palette=["#ffeedd", "#ffeedd", "#abc123"])] + self.four[1:])]
        for raw in invalid:
            with self.subTest(raw=raw), self.assertRaises(ProviderError):
                nadeau_design.plan(self.request, {"provider": "codex"}, secret, self.job,
                                   run_cli=lambda *args: raw)
            self.assertEqual(target.read_text(), "Existing result")

    @unittest.skipIf(Image is None, "Pillow is required for raster references")
    def test_api_providers_get_board_pixels_in_existing_secure_transport(self):
        source = self.reference("swatch.png", "orange")
        self.request["references"] = [str(source)]
        raw = reply(self.four)
        cases = {
            "anthropic": {"content": [{"type": "text", "text": raw}]},
            "gemini": {"candidates": [{"content": {"parts": [{"text": raw}]}}]},
            "openai": {"choices": [{"message": {"content": raw}}]},
        }
        for provider, mock_response in cases.items():
            with self.subTest(provider=provider), patch("production_assistant._request", return_value=json.dumps(mock_response).encode()) as transport:
                nadeau_design.plan(self.request, {"provider": provider, "model": "text-model"}, "test-secret", self.job)
                _, _, payload = transport.call_args.args
                self.assertNotIn("test-secret", json.dumps(payload))
                if provider == "anthropic":
                    encoded = payload["messages"][0]["content"][1]["source"]["data"]
                elif provider == "gemini":
                    encoded = payload["contents"][0]["parts"][1]["inlineData"]["data"]
                else:
                    encoded = payload["messages"][1]["content"][1]["image_url"]["url"].split(",", 1)[1]
                with Image.open(BytesIO(base64.b64decode(encoded))) as board:
                    self.assertEqual(board.size, (64, 32))
                    self.assertEqual(board.getpixel((10, 10)), (255, 165, 0))

    @unittest.skipIf(Image is None, "Pillow is required for image processing")
    def test_imagery_for_review_keeps_aspect_alpha_and_srgb_strips_metadata(self):
        source = self.job / "provider-original.png"
        metadata = PngImagePlugin.PngInfo()
        metadata.add_text("Description", "Provider side metadata")
        Image.new("RGBA", (4000, 2000), (147, 18, 201, 128)).save(source, pnginfo=metadata)
        original = source.read_bytes()
        reference = self.reference("reference.png", "green")

        def codex(folder, request):
            self.assertEqual(folder, self.job)
            self.assertIn("unlettered product", request["prompt"])
            self.assertIn("Matte ceramic planter", request["prompt"])
            self.assertTrue(Path(request["reference"]).is_file())
            return source

        target = nadeau_design.imagery({"design": design(), "references": [str(reference)]},
                                       {"provider": "codex"}, "", self.job, generate_codex=codex)
        self.assertEqual(target.name, "product-image.png")
        with Image.open(target) as image:
            self.assertEqual(image.size, (3072, 1536))
            self.assertEqual(image.mode, "RGBA")
            self.assertEqual(image.getpixel((20, 20))[3], 128)
            self.assertNotIn("Description", image.info)
            profile = ImageCms.ImageCmsProfile(BytesIO(image.info["icc_profile"]))
            self.assertIn("sRGB", ImageCms.getProfileDescription(profile))
        self.assertEqual(source.read_bytes(), original)

    @unittest.skipIf(Image is None, "Pillow is required for image processing")
    def test_bad_image_has_actionable_error_and_existing_output_is_preserved(self):
        reference = self.job / "corrupt.png"
        reference.write_text("This is not an image.")
        target = self.job / "product-image.png"
        target.write_bytes(b"previous image")
        with self.assertRaisesRegex(ProviderError, "Reference 1:.*could not be read"):
            nadeau_design.imagery({"design": design(), "references": [str(reference)]},
                                  {"provider": "codex"}, "", self.job)
        self.assertEqual(target.read_bytes(), b"previous image")


if __name__ == "__main__":
    unittest.main()
