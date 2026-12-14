#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

python3 - <<'PY'
import plistlib
import re
import subprocess
import sys
from pathlib import Path

errors = []

def fail(msg):
    errors.append(msg)

# 1. ProMotion Info.plist & spelling guard
plist_path = Path("Example/DLExample/Info.plist")
if not plist_path.exists():
    fail("Missing Example/DLExample/Info.plist")
else:
    r = subprocess.run(["plutil", "-lint", str(plist_path)], capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"plutil -lint failed: {r.stderr or r.stdout}")
    with plist_path.open("rb") as f:
        data = plistlib.load(f)
    if data.get("CADisableMinimumFrameDurationOnPhone") is not True or set(data.keys()) != {"CADisableMinimumFrameDurationOnPhone"}:
        fail("Example/DLExample/Info.plist must set only CADisableMinimumFrameDurationOnPhone = true")

for scan_root in [Path("Sources"), Path("Tests"), Path("Example"), Path("Package.swift"), Path("Scripts")]:
    paths = [scan_root] if scan_root.is_file() else sorted(scan_root.rglob("*"))
    for p in paths:
        if not p.is_file() or p == Path("Scripts/lint.sh"):
            continue
        try:
            text = p.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        if "CADisableMinimumFrameDurationClamp" in text:
            fail(f"Forbidden look-alike key CADisableMinimumFrameDurationClamp found in {p}")
        if p.parts[0] == "Example" and "INFOPLIST_KEY_CADisableMinimumFrameDurationOnPhone" in text:
            fail(f"Ineffective INFOPLIST_KEY_CADisableMinimumFrameDurationOnPhone found in {p}")

# 2. Xcode project & repository hygiene guard
pbx = Path("Example/DLExample.xcodeproj/project.pbxproj")
if pbx.exists():
    pbx_text = pbx.read_text(encoding="utf-8")
    for forbidden in ["DEVELOPMENT_TEAM", "SWIFT_VERSION = 5.0", "CODE_SIGN_ENTITLEMENTS"]:
        if forbidden in pbx_text:
            fail(f"Forbidden setting '{forbidden}' in {pbx}")

if Path(".git").exists():
    # Check non-deleted tracked files and non-ignored untracked files
    tracked = set(subprocess.run(["git", "ls-files"], capture_output=True, text=True, check=True).stdout.splitlines())
    deleted = set(subprocess.run(["git", "ls-files", "--deleted"], capture_output=True, text=True, check=True).stdout.splitlines())
    untracked = set(subprocess.run(["git", "ls-files", "--others", "--exclude-standard"], capture_output=True, text=True, check=True).stdout.splitlines())
    candidates = sorted((tracked - deleted) | untracked)
else:
    candidates = sorted(str(p) for p in Path(".").rglob("*") if ".git" not in p.parts)

for rel in candidates:
    if "IDEWorkspaceChecks.plist" in rel or "project.xcworkspace" in rel:
        fail(f"Auto-generated Xcode artifact must not be tracked: {rel}")

# 3. Concurrency, performance & CoreVideo safety guards
def strip_swift_comments(src: str) -> str:
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        # Handle raw strings #"..."# and regular strings "..."
        if c == "#" or c == '"':
            j = i
            while j < n and src[j] == "#":
                j += 1
            hashes = j - i
            if j < n and src[j] == '"':
                out.append(src[i : j + 1])
                i = j + 1
                end_marker = '"' + ("#" * hashes)
                while i < n:
                    if hashes == 0 and src[i] == "\\" and i + 1 < n:
                        out.append(src[i : i + 2])
                        i += 2
                        continue
                    if src.startswith(end_marker, i):
                        out.append(end_marker)
                        i += len(end_marker)
                        break
                    out.append(src[i])
                    i += 1
                continue
        if c == "/" and i + 1 < n and src[i + 1] == "/":
            while i < n and src[i] != "\n":
                i += 1
        elif c == "/" and i + 1 < n and src[i + 1] == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if src[i : i + 2] == "/*":
                    depth += 1
                    i += 2
                elif src[i : i + 2] == "*/":
                    depth -= 1
                    i += 2
                else:
                    i += 1
        else:
            out.append(c)
            i += 1
    return "".join(out)

def extract_deinit_bodies(code: str) -> list[str]:
    bodies = []
    for m in re.finditer(r"\bdeinit\s*\{", code):
        depth = 1
        start = m.end()
        i = start
        while i < len(code) and depth > 0:
            if code[i] == "{":
                depth += 1
            elif code[i] == "}":
                depth -= 1
            i += 1
        bodies.append(code[start : i - 1])
    return bodies

src_files = sorted(Path("Sources/DisplayLink").glob("*.swift"))
combined_code = ""
for sf in src_files:
    code = strip_swift_comments(sf.read_text(encoding="utf-8"))
    combined_code += f"\n// FILE: {sf.name}\n" + code
    if "UUID(" in code:
        fail(f"UUID() allocation forbidden in {sf}; use monotonic UInt64 IDs")
    for body in extract_deinit_bodies(code):
        if "MainActor.assumeIsolated" in body and "Thread.isMainThread" not in body:
            fail(f"Unguarded MainActor.assumeIsolated in deinit of {sf}")

if "CVDisplayLinkSetOutputHandler" in combined_code:
    if not re.search(r"=\s*CVDisplayLinkSetOutputHandler\b|CVDisplayLinkSetOutputHandler\([^)]*\)[^{]*\{[\s\S]*?\}\s*==\s*kCVReturnSuccess", combined_code):
        fail("CVDisplayLinkSetOutputHandler return status must be checked against kCVReturnSuccess")

# 4. Test hygiene guards (from recurring ablation failure modes)
for tf in sorted(Path("Tests/DisplayLinkTests").glob("*.swift")):
    tcode = strip_swift_comments(tf.read_text(encoding="utf-8"))
    if tf.name != "TestSupport.swift" and (
        "SharedDisplayLink.isSuspended =" in tcode or "SharedDisplayLink.makePlatformLink =" in tcode
    ):
        if ": DisplayLinkTestCase" not in tcode:
            fail(f"{tf} mutates SharedDisplayLink global test state without inheriting DisplayLinkTestCase")
    if tf.name == "FrameDeliveryTests.swift" and ("Task.sleep" in tcode or "spinMainRunLoop" in tcode):
        fail(f"{tf} must remain deterministic with zero real-time sleeps")

# 5. Package.swift floor verification
pkg_text = Path("Package.swift").read_text(encoding="utf-8")
for required in [
    "// swift-tools-version: 6.2",
    ".iOS(.v15)",
    ".macOS(.v12)",
    ".macCatalyst(.v15)",
    ".tvOS(.v15)",
    ".visionOS(.v1)",
]:
    if required not in pkg_text:
        fail(f"Package.swift missing required declaration: {required}")

# 6. Public API surface snapshot guard
expected_public = sorted([
    "public extension View",
    "public final class DisplayLink",
    "public init(context: DisplayLinkContext = .main, preferredFrameRateRange: DisplayLinkFrameRateRange = .default)",
    "public init(minimum: Float = 60, maximum: Float = 120, preferred: Float = 120)",
    "public init(timestamp: TimeInterval, targetTimestamp: TimeInterval)",
    "public let targetTimestamp: TimeInterval",
    "public let timestamp: TimeInterval",
    "public protocol DisplayLinkDelegate: AnyObject",
    "public static func screen(_ screen: NSScreen) -> DisplayLinkContext",
    "public static func screen(_ screen: UIScreen) -> DisplayLinkContext",
    "public static func view(_ view: NSView) -> DisplayLinkContext",
    "public static func view(_ view: UIView) -> DisplayLinkContext",
    "public static let `default` = DisplayLinkFrameRateRange()",
    "public static var main: DisplayLinkContext",
    "public struct DisplayLinkContext",
    "public struct DisplayLinkFrame: Sendable, Equatable",
    "public struct DisplayLinkFrameRateRange: Sendable, Hashable",
    "public var context: DisplayLinkContext",
    "public var duration: TimeInterval",
    "public var frames: AsyncStream<DisplayLinkFrame>",
    "public var isPaused = false",
    "public var maximum: Float",
    "public var minimum: Float",
    "public var preferred: Float",
    "public var preferredFrameRateRange: DisplayLinkFrameRateRange",
    "public weak var delegate: (any DisplayLinkDelegate)?",
])

actual_public = []
for sf in src_files:
    code = strip_swift_comments(sf.read_text(encoding="utf-8"))
    for line in code.splitlines():
        s = line.strip()
        if s.startswith("public "):
            decl = s.split("{", 1)[0].strip()
            actual_public.append(decl)
actual_public.sort()

if actual_public != expected_public:
    missing = sorted(set(expected_public) - set(actual_public))
    extra = sorted(set(actual_public) - set(expected_public))
    fail(f"Public API snapshot mismatch. Missing: {missing}; Extra: {extra}")

swiftui_code = strip_swift_comments(Path("Sources/DisplayLink/DisplayLink+SwiftUI.swift").read_text(encoding="utf-8"))
for sig_part in [
    "func onDisplayLink(",
    "preferredFrameRateRange: DisplayLinkFrameRateRange = .default",
    "isPaused: Bool = false",
    "perform action: @escaping @MainActor (DisplayLinkFrame) -> Void",
    ") -> some View",
]:
    if sig_part not in swiftui_code:
        fail(f"Missing expected SwiftUI API signature piece: {sig_part}")

if errors:
    for e in errors:
        print(f"[LINT FAIL] {e}", file=sys.stderr)
    sys.exit(1)

print("[LINT OK] All static, Info.plist, hygiene, concurrency, and public API guards passed.")
PY
