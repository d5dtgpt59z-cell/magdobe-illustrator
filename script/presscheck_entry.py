"""App entry point for the separately licensed PressCheck production process."""
import argparse
import json
from pathlib import Path
import sys

from presscheck.desktop_worker import main


def run_nadeau():
    from nadeau_checks import run

    parser = argparse.ArgumentParser(prog="PressCheckWorker nadeau-checks")
    parser.add_argument("--job", type=Path, required=True)
    options = parser.parse_args(sys.argv[2:])
    folder = options.job.resolve()
    try:
        request = json.loads((folder / "request.json").read_text(encoding="utf-8"))
        if request.get("operation") == "press_pdf":
            from nadeau_print import run as export_press_pdf
            result = export_press_pdf(folder, request)
        else:
            result = run(folder, request)
        (folder / "result.json").write_text(json.dumps(result, allow_nan=False), encoding="utf-8")
        print(json.dumps({"ok": True}))
    except (OSError, RuntimeError, ValueError) as error:
        print(json.dumps({"ok": False, "error": str(error)[:1000]}))


if __name__ == "__main__":
    try:
        if sys.argv[1:2] == ["nadeau-checks"]:
            run_nadeau()
        else:
            main()
    except Exception as error:
        print(json.dumps({"error": str(error)[:500]}), file=sys.stderr)
        raise SystemExit(1)
