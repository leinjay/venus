"""Attach the offline street map to an unsigned VenusTools IPA before signing."""
import argparse
from pathlib import Path
import shutil
import sqlite3
import zipfile


def embed(ipa, database, output):
    root = "Payload/VenusTools.app/"
    with sqlite3.connect(database.resolve().as_uri()+"?mode=ro", uri=True) as db:
        meta = dict(db.execute("SELECT key,value FROM metadata"))
        if meta.get("schema") != "1" or not db.execute("SELECT 1 FROM features LIMIT 1").fetchone():
            raise ValueError("Missing AtlasCity features or unsupported version")
    db.close()
    with zipfile.ZipFile(ipa) as package:
        if root+"AtlasDrive/drive.js" not in package.namelist():
            raise ValueError("AtlasDrive not found")
        if root+"AtlasCity.sqlite" in package.namelist() or root+"_CodeSignature/CodeResources" in package.namelist():
            raise ValueError("Expected an unsigned application without an embedded city database")
    with ipa.open("rb") as src, output.open("xb") as dest:
        shutil.copyfileobj(src, dest)
    with zipfile.ZipFile(output, "a") as package:
        package.write(database, root+"AtlasCity.sqlite", compress_type=zipfile.ZIP_DEFLATED, compresslevel=2)
    with zipfile.ZipFile(output) as package:
        if package.testzip() is not None:
            raise ValueError("IPA integrity check failed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("ipa", "database", "output"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    embed(args.ipa, args.database, args.output)
