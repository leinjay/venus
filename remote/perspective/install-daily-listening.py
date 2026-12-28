"""Install the daily listening generator and publisher checks in Venus Remotes."""
import argparse
import os
from pathlib import Path
import subprocess
from tempfile import NamedTemporaryFile, TemporaryDirectory


def replace(path, data):
    with NamedTemporaryFile(dir=path.parent, delete=False) as file:
        file.write(data)
    os.replace(file.name, path)


def install(root):
    here = Path(__file__).resolve().parent
    patch = here / "daily-listening.patch"
    tasks = Path("code/dagu_task")
    publisher = Path("app/venus_perspective/src/publish-english.ts")
    browser = Path("app/venus_perspective/browser/journal.ts")
    bundle = Path("app/venus_perspective/dist/journal.js")
    helper = tasks / "daily_listening.py"
    files = [tasks / "english_daily.py", tasks / "english_media.py", publisher]
    originals = {path: (root / path).read_bytes() for path in files}
    if b"const nativeFile" not in originals[publisher]:
        raise RuntimeError("Run install-lessons.py first")
    originals[helper] = (root / helper).read_bytes() if (root / helper).exists() else None
    with TemporaryDirectory() as temp:
        stage = Path(temp)
        for path in files:
            (stage / path).parent.mkdir(parents=True, exist_ok=True)
            (stage / path).write_bytes(originals[path])
            apply = ["git", "apply", "--include=" + path.as_posix(), str(patch)]
            if subprocess.run([*apply, "--reverse", "--check"], cwd=stage, capture_output=True).returncode:
                subprocess.run(apply, cwd=stage, check=True)
        # Let the browser play the mirrored file while word alignment is still running.
        for path in (browser, bundle):
            data = originals[path] = (root / path).read_bytes()
            old = b"localMediaURL(recording?.audioFile, 'mp3')"
            new = b"localMediaURL(material.audioFile ?? recording?.audioFile, 'mp3')"
            data = data.replace(old, new)
            if data.count(new) != 1:
                raise ValueError(f"Unexpected listening player in {path}")
            if path == browser:
                marker = b"    audioUrl?: string;"
                sep = b"\r\n" if b"\r\n" in data else b"\n"
                fields = marker + sep + b"    audioFile?: string;"
                if fields not in data:
                    if data.count(marker) != 1:
                        raise ValueError("Unexpected Material type")
                    data = data.replace(marker, fields)
            (stage / path).parent.mkdir(parents=True, exist_ok=True)
            (stage / path).write_bytes(data)
            files.append(path)
        (stage / helper).write_bytes((here / helper.name).read_bytes())
        for path in (stage / tasks).glob("*.py"):
            compile(path.read_bytes(), path.name, "exec")
        subprocess.run([root / "macos/runtime/node/bin/node", "--check", stage / publisher], check=True)
        subprocess.run([root / "macos/runtime/node/bin/node", "--check", stage / bundle], check=True)
        changed = []
        try:
            for path in [helper, *files]:
                data = (stage / path).read_bytes()
                if data != originals[path]:
                    replace(root / path, data)
                    changed.append(path)
        except Exception:
            for path in reversed(changed):
                if originals[path] is None:
                    (root / path).unlink()
                else:
                    replace(root / path, originals[path])
            raise
    print(f"Daily listening files updated: {len(changed)}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    install(parser.parse_args().root.resolve())
