"""Run native authorization and prompt checks without UI, credentials or network."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

MAC = Path(__file__).resolve().parents[1] / "Index Tools/Mac App"
HARNESS = r'''
#import "workspace.m"
#import "assistant.m"

int main(void) {
    @autoreleasepool {
        NSMutableDictionary *draft = [@{
            @"privacy":@"local", @"permissions":@{@"translate-only":@YES},
            @"checked":@"2024-02-29", @"policySource":@"fictional policy", @"language":@"English",
            @"reports":@{@"author":@{@"text":@"original-author"}, @"editor":@{@"text":@"original-editor"}},
            @"notes":@{@"core|Evidence?":@{@"text":@"private example", @"route":@"private"},
                       @"core|Scope?":@{@"text":@"editors only", @"route":@"editor"},
                       @"survey|Boundaries?":@{@"text":@"sınırlı", @"location":@"p. 7", @"route":@"major"}},
            @"designs":@{@"survey":@YES}
        } mutableCopy];
        NSMutableDictionary *request = [@{
            @"mode":@"translate-only", @"policy":@"translate-only", @"privacy":@"local", @"scope":@"assessment",
            @"key":@"core|Evidence?", @"text":@"private example", @"question":@"Evidence?",
            @"location":@"", @"route":@"private", @"audience":@"private", @"language":@"English"
        } mutableCopy];
        NSDictionary *single = authorizedAssistance(draft,request);
        assert([instructions(single) containsString:@"Do not polish"]);
        assert([single[@"text"] containsString:@"private example"]);
        assert(![single[@"text"] containsString:@"editors only"]);
        for (NSString *field in @[@"audience",@"route",@"location",@"text",@"question",@"key",@"policy",@"privacy",@"language",@"scope"]) {
            NSMutableDictionary *bad = [request mutableCopy];
            bad[field] = @"changed";
            assert(!authorizedAssistance(draft,bad));
        }
        for (NSString *date in @[@"2023-02-29",@"0000-00-00",@"2999-09-10",@"yesterday"]) {
            draft[@"checked"] = date;
            assert(!authorizedAssistance(draft,request));
        }
        draft[@"checked"] = @"2024-02-29";
        draft[@"policySource"] = @" ";
        assert(!authorizedAssistance(draft,request));
        draft[@"policySource"] = @"fictional policy";
        draft[@"permissions"] = @{@"translate-only":@1};
        assert(!authorizedAssistance(draft,request));
        draft[@"permissions"] = @{@"polish":@YES};
        request[@"mode"] = request[@"policy"] = @"polish";
        assert(!authorizedAssistance(draft,request));
        request[@"scope"] = @"report";
        request[@"audience"] = @"author";
        request[@"text"] = @"original-author";
        for (NSString *mode in @[@"polish",@"translate-only",@"translate"]) {
            request[@"mode"] = request[@"policy"] = mode;
            draft[@"permissions"] = @{mode:@YES};
            NSDictionary *payload = authorizedAssistance(draft,request);
            assert([payload[@"text"] isEqual:@"original-author"]);
            assert(instructions(payload).length);
            request[@"text"] = @"original-editor";
            assert(!authorizedAssistance(draft,request));
            request[@"text"] = @"original-author";
        }
        request[@"mode"] = request[@"policy"] = @"synthesize";
        NSDictionary *major = @{@"key":@"survey|Boundaries?", @"question":@"Boundaries?", @"location":@"p. 7",
                                @"route":@"major", @"text":@"sınırlı", @"extra":@"private example"};
        request[@"assessments"] = @[major];
        assert(!authorizedAssistance(draft,request));
        draft[@"permissions"] = @{@"synthesize":@YES};
        NSDictionary *synthesis = authorizedAssistance(draft,request);
        assert([instructions(synthesis) containsString:@"first-person"]);
        NSString *body = synthesis[@"text"];
        assert([body containsString:@"Boundaries?"] && [body containsString:@"p. 7"] && [body containsString:@"sınırlı"]);
        assert(![body containsString:@"original-author"] && ![body containsString:@"private example"]);
        assert(![body containsString:@"editors only"] && ![body containsString:@"original-editor"]);
        draft[@"hidden"] = @{@"survey|Boundaries?":@YES};
        assert(!authorizedAssistance(draft,request));
        draft[@"hidden"] = @{};
        draft[@"designs"] = @{};
        assert(!authorizedAssistance(draft,request));
        draft[@"designs"] = @{@"survey":@YES};
        NSDictionary *editor = @{@"key":@"core|Scope?",@"question":@"Scope?",@"text":@"editors only",
                                 @"location":@"",@"route":@"editor"};
        NSDictionary *private = @{@"key":@"core|Evidence?",@"question":@"Evidence?",@"text":@"private example",
                                  @"location":@"",@"route":@"private"};
        for (NSArray *bad in @[@[],@[major,editor],@[major,private],@[major,major],@[NSNull.null]]) {
            request[@"assessments"] = bad;
            assert(!authorizedAssistance(draft,request));
        }
        request[@"audience"] = @"editor";
        request[@"text"] = @"original-editor";
        request[@"assessments"] = @[editor];
        assert([authorizedAssistance(draft,request)[@"text"] containsString:@"editors only"]);
        request[@"assessments"] = @[major];
        assert(!authorizedAssistance(draft,request));
    }
}
'''


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "Mac build tools required")
class NativeAssistance(unittest.TestCase):
    def test_scoped_prompts_and_privacy(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "check.m").write_text(HARNESS, encoding="utf-8")
            sources = ["reader", "drafts", "evidence", "report", "plan", "loopback", "identity",
                       "inference", "localmodel"]
            frameworks = ["Cocoa", "Security", "WebKit", "PDFKit", "Quartz", "CoreText",
                          "CoreGraphics", "UniformTypeIdentifiers"]
            subprocess.run(["xcrun", "clang", "-fobjc-arc", "-I", MAC, "check.m",
                            *(MAC / (src + ".m") for src in sources),
                            *(flag for name in frameworks for flag in ["-framework", name]),
                            "-o", "check"], cwd=root, check=True, timeout=120)
            subprocess.run([root / "check"], cwd=root, check=True, timeout=30)
