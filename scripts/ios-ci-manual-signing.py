#!/usr/bin/env python3
"""Switch the Runner target's Release configuration to manual App Store signing.

Used by .github/workflows/ios-testflight.yml on the CI checkout only: the
committed project keeps automatic signing for developers. CI cannot use
automatic signing without creating a new certificate on the team for every
fresh runner, so it signs with the Apple Distribution certificate and the
"NexVault App Store" profile instead.

    scripts/ios-ci-manual-signing.py app/ios/Runner.xcodeproj/project.pbxproj \
        vn.dsai.nexvault "NexVault App Store"

Exits non-zero unless exactly one Release configuration has that bundle id.
"""

import re
import sys


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    path, bundle_id, profile = sys.argv[1:]
    text = open(path, encoding="utf-8").read()

    pattern = re.compile(
        r"(/\* Release \*/ = \{\s*isa = XCBuildConfiguration;.*?buildSettings = \{\n)(.*?)(\n\t\t\t\};)",
        re.S,
    )
    matches = [m for m in pattern.finditer(text) if f"PRODUCT_BUNDLE_IDENTIFIER = {bundle_id};" in m.group(2)]
    if len(matches) != 1:
        sys.exit(f"expected one Release configuration for {bundle_id}, found {len(matches)}")
    m = matches[0]

    settings = {
        "CODE_SIGN_STYLE": "Manual",
        '"CODE_SIGN_IDENTITY[sdk=iphoneos*]"': '"iPhone Distribution"',
        '"PROVISIONING_PROFILE_SPECIFIER[sdk=iphoneos*]"': f'"{profile}"',
    }
    body = m.group(2)
    for key in settings:
        body = re.sub(rf"\n\t*{re.escape(key)} = [^\n]*;", "", "\n" + body)[1:]
    added = "".join(f"\t\t\t\t{key} = {value};\n" for key, value in settings.items())
    text = text[: m.start(2)] + added + body + text[m.end(2) :]

    open(path, "w", encoding="utf-8").write(text)
    print(f"Release of {bundle_id}: manual signing with profile {profile!r}")


if __name__ == "__main__":
    main()
