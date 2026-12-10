"""Inspect native report bytes for accidental attribution with fictional content."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from xml.etree import ElementTree
from zipfile import ZipFile

MAC = Path(__file__).resolve().parents[1] / "Index Tools/Mac App"
HARNESS = r'''
#import <PDFKit/PDFKit.h>
#import "report.m"
int main(void) {
    @autoreleasepool {
        for (NSString *marker in @[@"author-example", @"editor-example"]) {
            NSString *text = [marker stringByAppendingString:@" — café"];
            for (NSString *fmt in @[@"pdf", @"docx", @"txt"]) {
                NSData *file = reviewData(text,fmt,nil);
                if (!file.length || ![file writeToFile:[marker stringByAppendingPathExtension:fmt] atomically:YES]) return 1;
                if ([fmt isEqual:@"pdf"]) {
                    PDFDocument *pdf = [[PDFDocument alloc] initWithData:file];
                    if (![pdf.string containsString:marker]) return 2;
                    for (NSString *field in @[PDFDocumentAuthorAttribute, PDFDocumentCreatorAttribute, PDFDocumentTitleAttribute])
                        if ([pdf.documentAttributes[field] length]) return 3;
                }
            }
        }
        return 0;
    }
}
'''


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "Mac build tools required")
class ReportPrivacy(unittest.TestCase):
    def test_native_export_properties(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "check.m").write_text(HARNESS, encoding="utf-8")
            subprocess.run(["xcrun", "clang", "-fobjc-arc", "-I", MAC, "check.m",
                            "-framework", "Cocoa", "-framework", "PDFKit", "-framework", "CoreText",
                            "-framework", "UniformTypeIdentifiers", "-o", "check"], cwd=root, check=True, timeout=60)
            subprocess.run([root / "check"], cwd=root, check=True, timeout=30)
            for marker in ("author-example", "editor-example"):
                self.assertEqual((root / (marker + ".txt")).read_text(), marker + " — café")
                with ZipFile(root / (marker + ".docx")) as doc:
                    self.assertIn(marker.encode(), doc.read("word/document.xml"))
                    for part in doc.namelist():
                        if part.endswith((".xml", ".rels")):
                            xml = doc.read(part)
                            self.assertNotIn(b"/Users/", xml)
                            self.assertNotIn(b"file://", xml)
                            for elt in ElementTree.fromstring(xml).iter():
                                if elt.tag.split("}")[-1].lower() in {"creator", "lastmodifiedby", "company", "manager"}:
                                    self.assertFalse((elt.text or "").strip(), part)
