"""Package the shared, verified browser assets for the NAS or desktop build mode."""
import gzip
import hashlib
import io
import os
from pathlib import Path
import sys
import tarfile
from tempfile import NamedTemporaryFile
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

NODE = "node-v24.22.3-linux-x64"
NODE_SHA256 = "4f2b175a6d53a5c617a80dba2676238a0688cef28c6da4eba35c7d844e66fcfb"
APP_ID = "com.repopress.Studio"
APP = "usr/lib/repopress-studio"
DOC = "usr/share/doc/repopress-studio"


def checked(path):
    if path.resolve() != path or not path.is_file():
        raise SystemExit(f"Missing or indirect workbench package input: {path}")
    return path.read_bytes()


def shared_files(root):
    server = root / "Sources/RepoPressWorkbenchServer"
    web = root / "Sources/PersonalSitePublisherMac/Resources"
    assets = [*server.glob("*.mjs"), server / "document_text.py", server / "workbench-standalone.css",
              web / "AppIcon.icns", *web.glob("workbench*.js"), web / "workbench.html",
              *web.glob("workbench*.css"), web / "workbench-en.json"]
    for name in ("katex", "mermaid"):
        assets.extend(web / "BlockPreview" / (name + suffix) for suffix in (".min.js", "-LICENSE.txt"))
    return {path.relative_to(root).as_posix(): checked(path) for path in assets}


def write_nas(output, root, assets):
    nas = root / "Packaging/linux/nas"
    files = {name: checked(nas / name) for name in (
        "README.md", "compose.yaml", "workbench.example.json", "Dockerfile.local-tools", "compose.models.yaml"
    )}
    files.update({name: checked(root / name) for name in ("LICENSE", "TRADEMARKS.md")})
    files.update({"app/" + name: data for name, data in assets.items()})
    with ZipFile(output, "w") as archive:
        for name, data in sorted(files.items()):
            entry = ZipInfo("repopress-nas/" + name)
            entry.external_attr = 0o100644 << 16
            archive.writestr(entry, data, compress_type=ZIP_DEFLATED)


def node_runtime(path):
    blob = path.read_bytes()
    if hashlib.sha256(blob).hexdigest() != NODE_SHA256:
        raise SystemExit(f"Expected the official {NODE}.tar.xz (SHA-256 {NODE_SHA256})")
    # Extract just the verified executable and its notices, never unpack a tree.
    with tarfile.open(fileobj=io.BytesIO(blob), mode="r:xz") as archive:
        return {dest: archive.extractfile(f"{NODE}/{name}").read() for dest, name in (
            (f"{APP}/node", "bin/node"), (f"{DOC}/node-LICENSE", "LICENSE")
        )}


def icon_png(icon):
    offset = 8
    while offset + 8 <= len(icon):
        length = int.from_bytes(icon[offset + 4:offset + 8], "big")
        if length < 8 or offset + length > len(icon):
            break
        if icon[offset:offset + 4] == b"ic08" and icon[offset + 8:offset + 16] == b"\x89PNG\r\n\x1a\n":
            return icon[offset + 8:offset + length]
        offset += length
    raise SystemExit("Missing 256px PNG in AppIcon.icns")


def tar_gz(files):
    # Stable owner, timestamp and permissions on both macOS and Linux hosts.
    buffer = io.BytesIO()
    with gzip.GzipFile(fileobj=buffer, mode="wb", mtime=0, compresslevel=6) as stream, \
            tarfile.open(fileobj=stream, mode="w", format=tarfile.GNU_FORMAT) as archive:
        directories = {str(parent) for path in files for parent in Path(path).parents if str(parent) != "."}
        for path in sorted(directories):
            entry = tarfile.TarInfo("./" + path)
            entry.type, entry.mode = tarfile.DIRTYPE, 0o755
            archive.addfile(entry)
        for path, data in sorted(files.items()):
            entry = tarfile.TarInfo("./" + path)
            entry.mode = 0o755 if path == f"{APP}/node" else 0o644
            entry.size = len(data)
            archive.addfile(entry, io.BytesIO(data))
    return buffer.getvalue()


def write_deb(output, root, assets, version, runtime):
    files = node_runtime(runtime)
    desktop = "Sources/RepoPressWorkbenchServer/desktop"
    for name in ("supervisor.py", "launcher.py", "session.mjs"):
        assets[f"{desktop}/{name}"] = checked(root / desktop / name)
    files.update({f"{APP}/{name}": data for name, data in assets.items()})
    files[f"{DOC}/copyright"] = checked(root / "LICENSE")
    files[f"{DOC}/TRADEMARKS.md"] = checked(root / "TRADEMARKS.md")
    files[f"usr/share/applications/{APP_ID}.desktop"] = checked(root / f"Packaging/linux/{APP_ID}.desktop")
    files[f"usr/share/icons/hicolor/256x256/apps/{APP_ID}.png"] = icon_png(
        assets["Sources/PersonalSitePublisherMac/Resources/AppIcon.icns"])
    control = f"""Package: repopress-studio
Version: {version}
Architecture: amd64
Section: editors
Priority: optional
Maintainer: RepoPress Studio
Installed-Size: {sum((len(data) + 1023) // 1024 for data in files.values())}
Depends: python3 (>= 3.10), python3-gi, gir1.2-gtk-3.0, libc6 (>= 2.28), libstdc++6, libgcc-s1, ca-certificates
Recommends: git, xdg-utils, fonts-noto-cjk
Description: Local Markdown web app with a desktop launcher
"""
    # deb(5) uses three short ar members. No maintainer scripts or system services.
    output.write(b"!<arch>\n")
    for name, data in (("debian-binary", b"2.0\n"), ("control.tar.gz", tar_gz({"control": control.encode()})),
                       ("data.tar.gz", tar_gz(files))):
        header = f"{name:<16}{0:<12}{0:<6}{0:<6}{'100644':<8}{len(data):<10}"
        output.write(header.encode("ascii") + b"`\n")
        output.write(data)
        if len(data) % 2:
            output.write(b"\n")


def package(root, dist, version, build, runtime=None):
    assets = shared_files(root)
    folder = dist / ("linux" if runtime else "nas")
    if folder.is_symlink():
        raise SystemExit("Refusing a symlinked package output directory")
    folder.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=folder) as temp:
        if runtime:
            # Debian packaging revisions allow upgrades within one preview build.
            write_deb(temp, root, assets, f"{version}~preview{build}-4", runtime)
        else:
            write_nas(temp, root, assets)
        temp.flush()
        temp.seek(0)
        digest = hashlib.sha256(temp.read()).hexdigest()
        name = "Linux-amd64" if runtime else "NAS"
        extension = "deb" if runtime else "zip"
        artifact = folder / f"RepoPress-{name}-{version}-b{build}-{digest[:12]}.{extension}"
        os.chmod(temp.name, 0o644)
        try:
            os.link(temp.name, artifact)
        except FileExistsError:
            if artifact.is_symlink() or hashlib.sha256(artifact.read_bytes()).hexdigest() != digest:
                raise SystemExit(f"Different file already exists: {artifact}")
        print(artifact)


if __name__ == "__main__":
    root, dist, version, build, *runtime = sys.argv[1:]
    package(Path(root).resolve(), Path(dist), version, build, *(Path(path) for path in runtime))
