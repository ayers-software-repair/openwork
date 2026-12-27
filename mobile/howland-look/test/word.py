#!/usr/bin/env python3
# Copyright Ayers Electronics Inc. All rights reserved.
"""Writes the Word files the checks read, with an archive writer that is not ours: word.py <new folder>."""
import io
import sys
import zipfile
from pathlib import Path

out = Path(sys.argv[1])
out.mkdir()
W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
MC = 'xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"'
HEAD = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
BODY = (f'{HEAD}<w:document {W} {MC}><w:body>'
        '<w:p><w:r><w:t>Boiler contract</w:t></w:r></w:p>'
        '<w:p><w:r><w:t xml:space="preserve">Caf\u00e9 &amp; </w:t></w:r><w:r><w:t>kitchen</w:t><w:tab/><w:t>85 dollars</w:t></w:r></w:p>'
        '<w:p><w:r><w:instrText>HYPERLINK "https://example.com/secret"</w:instrText></w:r><w:del><w:r><w:delText>old price</w:delText></w:r></w:del></w:p>'
        '<mc:AlternateContent><mc:Choice><w:p><w:r><w:t>Boxed</w:t></w:r></w:p></mc:Choice>'
        '<mc:Fallback><w:p><w:r><w:t>Boxed</w:t></w:r></w:p></mc:Fallback></mc:AlternateContent>'
        '</w:body></w:document>')


def write(name, document, method=zipfile.ZIP_DEFLATED, more=()):
    with zipfile.ZipFile(out / name, "w", method) as archive:
        archive.writestr("[Content_Types].xml", HEAD)
        archive.writestr("word/document.xml", document)
        for path, content in more:
            archive.writestr(path, content)


inner = io.BytesIO()
with zipfile.ZipFile(inner, "w") as nested:
    nested.writestr("word/document.xml", BODY.replace("Boiler", "Nested"))
write("normal.docx", BODY, more=[
    ("word/header1.xml", f'{HEAD}<w:hdr {W}><w:p><w:r><w:t>Letterhead</w:t></w:r></w:p></w:hdr>'),
    ("word/vbaProject.bin", b"macro"),
    ("word/embeddings/inner.docx", inner.getvalue()),
    ("word/_rels/document.xml.rels", f'{HEAD}<Relationships/>'),
])
write("stored.docx", BODY, zipfile.ZIP_STORED)
normal = (out / "normal.docx").read_bytes()
at = normal.index(b"word/document.xml") + 60
(out / "damaged.docx").write_bytes(normal[:at] + bytes(b ^ 0xFF for b in normal[at:at + 8]) + normal[at + 8:])
(out / "short.docx").write_bytes(normal[:len(normal) // 2])
(out / "empty.docx").write_bytes(b"")
write("broken.docx", BODY[:-20])
write("tricks.docx", BODY.replace("<w:document", '<!DOCTYPE d [<!ENTITY a "aaaa">]><w:document', 1))
write("oversized.docx", BODY.replace("kitchen", "k" * (21 << 20)))
# Promises a small part and unpacks into a large one.
size = (21 << 20) + len(BODY.encode()) - len("kitchen")
lying = (out / "oversized.docx").read_bytes()
assert lying.count(size.to_bytes(4, "little")) == 2
(out / "lying.docx").write_bytes(lying.replace(size.to_bytes(4, "little"), (1000).to_bytes(4, "little")))
write("long.docx", BODY.replace("kitchen", "word " * (500 << 10)))
with zipfile.ZipFile(out / "other.docx", "w") as archive:
    archive.writestr("xl/workbook.xml", HEAD)
