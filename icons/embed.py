"""Put icons/sheet.png into Eleven.lua as base64, between the ICON SHEET markers.

Run from the repository root after rendering a new sheet:  python icons/embed.py
Eleven writes the picture into the executor's workspace itself, so it never has to download it.
"""
import base64
import pathlib
import re

root = pathlib.Path(__file__).resolve().parent.parent
png = (root / "icons" / "sheet.png").read_bytes()
assert png[:8] == b"\x89PNG\r\n\x1a\n", "icons/sheet.png isn't a PNG"
b64 = base64.b64encode(png).decode("ascii")
lines = "\n".join(b64[i:i + 120] for i in range(0, len(b64), 120))
block = "-- ICON SHEET BEGIN (written by icons/embed.py from icons/sheet.png, %d bytes)\nApp.ICON_PNG = [[\n%s\n]]\n-- ICON SHEET END" % (len(png), lines)

path = root / "Eleven.lua"
raw = path.read_bytes().decode("utf-8")
crlf = "\r\n" in raw
text = raw.replace("\r\n", "\n")
new, n = re.subn(r"-- ICON SHEET BEGIN.*?-- ICON SHEET END", lambda m: block, text, flags=re.S)
if n != 1:
    raise SystemExit("couldn't find the ICON SHEET markers in Eleven.lua")
if crlf:
    new = new.replace("\n", "\r\n")
path.write_bytes(new.encode("utf-8"))
print("embedded %d bytes as %d characters of base64" % (len(png), len(b64)))
