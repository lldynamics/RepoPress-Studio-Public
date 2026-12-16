"""Extract readable text and metadata from a DOCX or EPUB received on stdin, without unpacking files."""

import io
import json
import posixpath
import re
import sys
import zipfile
from urllib.parse import unquote, urlsplit
from xml.etree import ElementTree as ET
from xml.parsers import expat


class Document:
    def __init__(self, archive):
        self.archive = archive
        self.remaining = 16 * 1024 * 1024
        members = archive.infolist()
        if len(members) > 4096 or len(set(archive.namelist())) != len(members):
            raise ValueError("invalid archive directory")

    def has(self, name):
        try:
            self.archive.getinfo(name)
            return True
        except KeyError:
            return False

    def xml(self, name):
        info = self.archive.getinfo(name)
        limit = min(4 * 1024 * 1024, self.remaining)
        if info.file_size > limit:
            raise ValueError("document exceeds the extraction limit")
        if info.compress_type not in (zipfile.ZIP_DEFLATED, zipfile.ZIP_STORED):
            raise ValueError("unsupported compression")
        # Read bounded decompressed chunks so spoofed ZIP directory sizes cannot OOM the worker.
        chunks = []
        total = 0
        with self.archive.open(info, "r") as stream:
            while True:
                chunk = stream.read(min(65536, limit + 1 - total))
                if not chunk:
                    break
                chunks.append(chunk)
                total += len(chunk)
                if total > limit:
                    raise ValueError("document exceeds the extraction limit")
        data = b"".join(chunks)
        self.remaining -= total
        # Enforce limits before constructing a tree. External resources are never opened.
        guard = expat.ParserCreate()
        depth = nodes = 0

        def start(*_):
            nonlocal depth, nodes
            depth += 1
            nodes += 1
            if depth > 96 or nodes > 100000:
                raise ValueError("XML exceeds the extraction limit")

        def end(*_):
            nonlocal depth
            depth -= 1

        def reject(*_):
            raise ValueError("custom XML entities are unsupported")

        guard.StartElementHandler = start
        guard.EndElementHandler = end
        guard.EntityDeclHandler = guard.ExternalEntityRefHandler = reject
        guard.Parse(data, True)
        return ET.fromstring(data)

    def _word_metadata(self):
        meta = {"title": "", "author": "", "summary": "", "language": ""}
        if not self.has("docProps/core.xml"):
            return meta
        try:
            root = self.xml("docProps/core.xml")
        except (ValueError, KeyError, ET.ParseError, expat.ExpatError):
            return meta
        for elem in root.iter():
            tag = elem.tag.rsplit("}", 1)[-1].lower()
            val = (elem.text or "").strip()
            if not val:
                continue
            if tag == "title" and not meta["title"]:
                meta["title"] = val
            elif tag == "creator" and not meta["author"]:
                meta["author"] = val
            elif tag in ("description", "subject") and not meta["summary"]:
                meta["summary"] = val
            elif tag == "language" and not meta["language"]:
                meta["language"] = val
        return meta

    def word(self):
        meta = self._word_metadata()
        root = self.xml("word/document.xml")
        body = root.find("{*}body")
        if body is None:
            raise ValueError("missing document body")
        lines = []
        for paragraph in body.iterfind(".//{*}p"):
            heading_level = 0
            is_list_item = False
            ppr = paragraph.find("{*}pPr")
            if ppr is not None:
                pstyle = ppr.find("{*}pStyle")
                if pstyle is not None:
                    val = next((v for k, v in pstyle.attrib.items() if k.endswith("val")), "")
                    m = re.match(r"^(?:heading|标题|title)\s*([1-6])?$", val.strip(), re.IGNORECASE)
                    if m:
                        heading_level = int(m.group(1)) if m.group(1) else 1
                if ppr.find("{*}numPr") is not None:
                    is_list_item = True
            parts = []
            for element in paragraph.iter():
                tag = element.tag.rsplit("}", 1)[-1]
                if tag == "t":
                    parts.append(element.text or "")
                elif tag in ("br", "cr", "tab"):
                    parts.append("\t" if tag == "tab" else "\n")
            text = "".join(parts).strip()
            if not text:
                continue
            if heading_level:
                lines.append(f"{'#' * min(6, heading_level)} {text}")
            elif is_list_item:
                lines.append(f"- {text}")
            else:
                lines.append(text)
        return {"body": "\n\n".join(lines), **meta}

    def epub(self):
        package = self.xml("META-INF/container.xml").find(".//{*}rootfile")
        if package is None:
            raise ValueError("missing EPUB package")
        package_name = package.attrib["full-path"]
        root = self.xml(package_name)
        meta = {"title": "", "author": "", "summary": "", "language": ""}
        metadata_el = root.find("./{*}metadata")
        if metadata_el is not None:
            creators = []
            for elem in metadata_el.iter():
                tag = elem.tag.rsplit("}", 1)[-1].lower()
                val = (elem.text or "").strip()
                if not val:
                    continue
                if tag == "title" and not meta["title"]:
                    meta["title"] = val
                elif tag == "creator":
                    creators.append(val)
                elif tag == "description" and not meta["summary"]:
                    meta["summary"] = val
                elif tag == "language" and not meta["language"]:
                    meta["language"] = val
            if creators:
                meta["author"] = ", ".join(dict.fromkeys(creators))
        items = {i.attrib["id"]: i for i in root.findall("./{*}manifest/{*}item")}
        chapters = []
        for ref in root.findall("./{*}spine/{*}itemref"):
            item = items[ref.attrib["idref"]]
            if item.get("media-type") not in ("application/xhtml+xml", "text/html"):
                continue
            href = urlsplit(item.attrib["href"])
            path = unquote(href.path)
            if href.scheme or href.netloc or path.startswith("/"):
                raise ValueError("external EPUB chapter")
            name = posixpath.normpath(posixpath.join(posixpath.dirname(package_name), path))
            if name.startswith("../"):
                raise ValueError("invalid EPUB chapter path")
            body = self.xml(name).find("{*}body")
            if body is not None:
                parts = []
                chapter_text(body, parts)
                cleaned = "\n".join(line.strip() for line in "".join(parts).splitlines() if line.strip())
                if cleaned:
                    chapters.append(cleaned)
        return {"body": "\n\n".join(chapters), **meta}


def chapter_text(element, parts):
    tag = element.tag.rsplit("}", 1)[-1].lower()
    if tag in ("style", "script", "noscript", "svg"):
        return
    if tag in ("h1", "h2", "h3", "h4", "h5", "h6"):
        heading_parts = []
        if element.text:
            heading_parts.append(element.text)
        for child in element:
            chapter_text(child, heading_parts)
            if child.tail:
                heading_parts.append(child.tail)
        heading_str = " ".join("".join(heading_parts).split())
        if heading_str:
            parts.append(f"\n\n{'#' * int(tag[1])} {heading_str}\n\n")
        return
    if tag == "li":
        parts.append("\n- ")
    elif tag in ("br", "p", "section", "div", "blockquote", "tr"):
        parts.append("\n")
    parts.append(element.text or "")
    for child in element:
        chapter_text(child, parts)
        parts.append(child.tail or "")


def main():
    args = sys.argv[1:]
    as_json = "--json" in args
    ext = next((a for a in args if a in (".docx", ".epub")), "")
    if not ext:
        raise ValueError("missing document extension")
    data = sys.stdin.buffer.read(6 * 1024 * 1024 + 1)
    if len(data) > 6 * 1024 * 1024:
        raise ValueError("file exceeds the upload limit")
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        doc = Document(archive)
        result = doc.word() if ext == ".docx" else doc.epub()
    body = result["body"].strip()
    if not body or len(body.encode("utf-8")) > 4 * 1024 * 1024:
        raise ValueError("empty or oversized text")
    result["body"] = body
    if as_json:
        sys.stdout.buffer.write(json.dumps(result, ensure_ascii=False).encode("utf-8"))
    else:
        sys.stdout.buffer.write(body.encode("utf-8"))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, RuntimeError, zipfile.BadZipFile, ET.ParseError, expat.ExpatError):
        sys.exit(1)
