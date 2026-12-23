#!/usr/bin/env python3
"""Move new 3D print downloads into the Syncthing inbox. Runs on a timer; stdlib only.

Sorting happens on the server (flux apps/media/printventory/sorter). Files already in
Downloads on the first run are left alone. Zips are only listed here, never extracted.
"""
import io, json, os, plistlib, subprocess, sys, time, zipfile
from pathlib import Path

EXTS = {".stl", ".3mf", ".obj", ".amf", ".gcode", ".step", ".stp", ".f3d", ".scad", ".fcstd",
        ".sldprt", ".ipt", ".skp", ".123dx", ".dxf"}
PARTIAL = (".crdownload", ".part", ".download", ".tmp")


def zip_has_models(source, depth=0):
    try:
        with zipfile.ZipFile(source) as z:
            for info in z.infolist():
                if info.filename.startswith("__MACOSX") or info.is_dir():
                    continue
                suffix = Path(info.filename).suffix.lower()
                if suffix in EXTS:
                    return True
                if suffix == ".zip" and depth == 0 and info.file_size < 200 * 1024**2:
                    if zip_has_models(io.BytesIO(z.read(info)), 1):
                        return True
    except (zipfile.BadZipFile, OSError, RuntimeError, NotImplementedError):
        pass
    return False


def source_url(path):
    try:
        if sys.platform == "darwin":
            raw = subprocess.run(["/usr/bin/xattr", "-px", "com.apple.metadata:kMDItemWhereFroms", str(path)],
                                 capture_output=True, text=True, check=True).stdout
            urls = plistlib.loads(bytes.fromhex("".join(raw.split())))
            return urls[-1] or urls[0]
        return os.getxattr(path, "user.xdg.origin.url").decode()
    except Exception:
        return ""


def signature(path):
    st = path.stat()
    return [st.st_size, st.st_mtime_ns]


def candidate(path):
    name = path.name.lower()
    if name.startswith(".") or name.endswith(PARTIAL) or path.is_symlink() or not path.is_file():
        return False
    if path.suffix.lower() not in EXTS | {".zip"} or path.stat().st_size == 0:
        return False
    # Firefox keeps an empty or growing "<name>.part" next to the target while downloading.
    return not any(path.with_name(path.name + ext).exists() for ext in PARTIAL)


def route(downloads, inbox, state, settle=5):
    downloads, inbox, state = Path(downloads), Path(inbox), Path(state)
    files = sorted(p for p in downloads.iterdir() if candidate(p))
    if not state.exists():
        state.parent.mkdir(parents=True, exist_ok=True)
        state.write_text(json.dumps({p.name: signature(p) for p in files}))
        print(f"first run: leaving {len(files)} existing files in {downloads}")
        return []
    baseline = json.loads(state.read_text())
    before = {p: signature(p) for p in files if baseline.get(p.name) != signature(p)}
    if before:
        time.sleep(settle)
    moved = []
    for path, sig in before.items():
        if not candidate(path) or signature(path) != sig:
            continue  # still being written; next run
        if path.suffix.lower() == ".zip" and not zip_has_models(path):
            continue
        inbox.mkdir(parents=True, exist_ok=True)
        dest, n = inbox / path.name, 2
        while dest.exists():
            dest, n = inbox / f"{path.stem} ({n}){path.suffix}", n + 1
        url = source_url(path)
        if url:
            dest.with_name(dest.name + ".source-url").write_text(url)
        os.rename(path, dest)
        print(f"moved {path.name} -> {dest}")
        moved.append(dest.name)
    return moved


if __name__ == "__main__":
    home = Path.home()
    route(home / "Downloads", home / "3DInbox", home / ".local/state/print-router/baseline.json")
