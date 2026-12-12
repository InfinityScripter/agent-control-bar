"""Prepare Finder's icon layout without opening a window on the build machine."""

import argparse
import hashlib
from pathlib import Path


TEMPLATE = Path(__file__).with_name("layout.dsstore")
CHECKSUM = Path(__file__).with_name("layout.sha256")


def checksum(name, data):
    # Finder keys the icon position by filename, so a rename needs a new template.
    return hashlib.sha256(name.encode() + b"\0" + data).hexdigest()


def generate(name):
    # Only needed to refresh the checked-in layout. CI and normal builds use the stdlib.
    from ds_store import DSStore

    with DSStore.open(str(TEMPLATE), "w+") as store:
        store["."]["bwsp"] = {
            "WindowBounds": "{{400, 540}, {480, 340}}",
            "ShowStatusBar": False, "ShowToolbar": False, "ShowTabView": False,
            "ContainerShowSidebar": False, "ShowSidebar": False,
        }
        store["."]["icvl"] = (b"type", b"icnv")
        store["."]["icvp"] = {
            "arrangeBy": "none", "iconSize": 100.0, "textSize": 12.0,
            "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
            "labelOnBottom": True, "showItemInfo": False, "showIconPreview": True,
            "backgroundType": 0, "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0,
            "backgroundColorBlue": 1.0, "viewOptionsVersion": 1,
        }
        store["."]["vSrn"] = (b"long", 1)
        store[name + ".app"]["Iloc"] = (130, 150)
        store["Applications"]["Iloc"] = (350, 150)
    CHECKSUM.write_text(checksum(name, TEMPLATE.read_bytes()) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--generate", action="store_true")
    mode.add_argument("output", nargs="?", type=Path)
    args = parser.parse_args()
    if args.generate:
        generate(args.name)
    else:
        try:
            data = TEMPLATE.read_bytes()
            expected = CHECKSUM.read_text(encoding="ascii").strip()
        except (OSError, UnicodeError) as error:
            parser.error(f"Cannot read the DMG layout ({error}). See CONTRIBUTING.md to regenerate it.")
        if checksum(args.name, data) != expected:
            parser.error("DMG layout changed or app renamed. Regenerate it as described in CONTRIBUTING.md.")
        args.output.write_bytes(data)
