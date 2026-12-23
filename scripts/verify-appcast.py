"""Check the single-release Sparkle feed against the exported app and final DMG."""
import base64
from pathlib import Path
import plistlib
import sys
import xml.etree.ElementTree as ET

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey


def verify(info_path, feed_path, dmg, repo):
    app = plistlib.loads(info_path.read_bytes())
    items = ET.parse(feed_path).findall("./channel/item")
    if len(items) != 1:
        raise ValueError("Expected one update in appcast.xml")
    item = items[0]
    ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
    version = app["CFBundleShortVersionString"]
    if (item.findtext(ns + "version") != app["CFBundleVersion"]
            or item.findtext(ns + "shortVersionString") != version):
        raise ValueError("Update version does not match the app")
    root = f"https://github.com/{repo}/releases"
    if app["SUFeedURL"] != f"{root}/latest/download/appcast.xml":
        raise ValueError("Unexpected update feed in Info.plist")
    entries = item.findall("enclosure")
    if len(entries) != 1:
        raise ValueError("Expected one installer in the update")
    entry = entries[0]
    if entry.get("url") != f"{root}/download/v{version}/{dmg.name}":
        raise ValueError("Incorrect download URL")
    if entry.get("length") != str(dmg.stat().st_size):
        raise ValueError("Incorrect installer length")
    key = Ed25519PublicKey.from_public_bytes(base64.b64decode(app["SUPublicEDKey"], validate=True))
    signature = base64.b64decode(entry.get(ns + "edSignature", ""), validate=True)
    try:
        key.verify(signature, dmg.read_bytes())
    except InvalidSignature as error:
        raise ValueError("Installer signature does not match the app's Sparkle key") from error


if __name__ == "__main__":
    try:
        verify(Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4])
    except (KeyError, ValueError, OSError, ET.ParseError) as error:
        sys.exit(f"Invalid Sparkle update: {error}")
    print("Update metadata and installer signature verified")
