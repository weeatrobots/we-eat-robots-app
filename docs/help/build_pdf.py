#!/usr/bin/env python3
"""Prints the user guide, docs/help/index.html, to PDF with Chrome.

  python3 docs/help/build_pdf.py     writes output/pdf/we-eat-robots-user-guide.pdf

The PDF is a printed edition of the HTML, not a second source: edit index.html and
print again. The page's print styles set A4, one section per page, and the brand fonts.
The pictures in img/ come from the app's own renderer
(`WeEatRobots --render <sample> <out.png> --plain`), converted to sRGB where the
renderer wrote an HDR file.
"""
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "output/pdf/we-eat-robots-user-guide.pdf"
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"


def main():
    if not pathlib.Path(CHROME).exists():
        sys.exit(f"Chrome is not at {CHROME}")
    OUT.parent.mkdir(parents=True, exist_ok=True)
    if OUT.exists():
        OUT.unlink()
    r = subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
                        "--allow-file-access-from-files", f"--print-to-pdf={OUT}",
                        (HERE / "index.html").as_uri()], capture_output=True, text=True)
    if r.returncode != 0 or not OUT.exists():
        sys.exit(f"Chrome did not write the PDF:\n{r.stderr}")
    print(f"wrote {OUT} ({OUT.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    main()
