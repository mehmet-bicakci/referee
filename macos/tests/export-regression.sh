#!/bin/zsh
set -eu
umask 077
here="${0:A:h}"
src="$here/../app"
test_home="$(mktemp -d /tmp/referee-export-test.XXXXXXXX)"
trap 'rm -rf -- "$test_home"' EXIT
xcrun clang -mmacosx-version-min=14.0 -fobjc-arc -Wall -O1 -framework Cocoa \
    -framework CoreText -framework CoreGraphics -framework PDFKit -framework UniformTypeIdentifiers \
    -I"$src" "$here/export-regression.m" "$src/report.m" -o "$test_home/check"
CFFIXED_USER_HOME="$test_home" HOME="$test_home" "$test_home/check" "$test_home"
python3 -c '
from zipfile import ZipFile
from xml.etree import ElementTree as E
from pathlib import Path
import sys
n={"w":"http://schemas.openxmlformats.org/wordprocessingml/2006/main"}
with ZipFile(Path(sys.argv[1])/"synthetic.docx") as z:
 x=E.fromstring(z.read("word/document.xml"))
 p=x.findall(".//w:p",n)
 bytext={"".join(t.text or "" for t in a.findall(".//w:t",n)):a for a in p}
 for name in ("Strengths","Major comments","Minor comments"):
    assert name in bytext and bytext[name].find(".//w:b",n) is not None,("unstyled section", name)
 assert "1. The fictional study reports an estimate of −0.23." in bytext
 assert "1. Check the word Ölçüm and the printed confidence interval." in bytext
 assert "Prepared by a human reviewer." in bytext
 if "docProps/core.xml" in z.namelist():
    for field in E.fromstring(z.read("docProps/core.xml")):
       if field.tag.split("}")[-1] in ("creator","lastModifiedBy","title","subject"):
          assert not (field.text or "").strip(),("unexpected identity-bearing metadata",field.tag)
 for name in z.namelist():
    assert "comment" not in name.lower()
print("DOCX headings, exact Unicode, and neutral document properties verified")
' "$test_home"
