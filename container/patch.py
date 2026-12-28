#!/usr/bin/env python3
"""Turns a LiveContainer checkout into Shadow. Usage: patch.py <checkout>

Every edit must match exactly once, so an engine update that moves things
fails loudly here instead of building something broken."""
import json, plistlib, shutil, sys
from pathlib import Path

lc, here = Path(sys.argv[1]), Path(__file__).resolve().parent.parent

def edit(path, *pairs):
    f = lc / path
    s = f.read_text()
    for old, new in pairs:
        assert s.count(old) == 1, f"{path}: found {s.count(old)}x: {old!r}"
        s = s.replace(old, new)
    f.write_text(s)

# Load Shadow before the engine reads its add-on settings.
edit("LiveContainer/LCBootstrap.m", (
    '    BOOL loadTweakToItself = [lcUserDefaults boolForKey:@"LCLoadTweaksToSelfv2"];\n    // LCAddOnsEnabled',
    '    if(!dlopen("@executable_path/Frameworks/ShadowAddOn.framework/ShadowAddOn", RTLD_LAZY)) {\n'
    '        NSLog(@"[Shadow] %s", dlerror());\n'
    '    }\n\n'
    '    BOOL loadTweakToItself = [lcUserDefaults boolForKey:@"LCLoadTweaksToSelfv2"];\n    // LCAddOnsEnabled'))

edit("LiveContainerSwiftUI/Models/LCTab.swift", (
    'title: "lc.tabView.apps".loc, systemImage: "square.stack.3d.up.fill"',
    'title: "Library", systemImage: "square.grid.2x2.fill"'))

edit("LiveContainerSwiftUI/App/LiveContainerSwiftUIApp.swift", (
    "                .environmentObject(DataManager.shared.model)\n",
    "                .environmentObject(DataManager.shared.model)\n"
    "                .tint(Color(red: 1.0, green: 0.655, blue: 0.33))\n"
    "                .preferredColorScheme(.dark)\n"))

info = lc / "LiveContainer/Info.plist"
d = plistlib.loads(info.read_bytes())
d["CFBundleDisplayName"] = "Shadow"
d["NSLocalNetworkUsageDescription"] = "Shadow connects to your own iPhone to pair, install and refresh apps. Apps in the Library may use this too."
d["BGTaskSchedulerPermittedIdentifiers"] += [
    "com.kdt.livecontainer.bgtask.shadow", "com.kdt.livecontainer.bgtask.shadow.long"]
info.write_bytes(plistlib.dumps(d))

art, assets = here / "App/Assets.xcassets", lc / "Resources/Assets.xcassets"
for name in ("AppIcon1024.png", "AppIconDark1024.png", "AppIconDark1024 1.png"):
    shutil.copy(art / "AppIcon.appiconset/icon.png", assets / "AppIcon.appiconset" / name)
shutil.copy(art / "AccentColor.colorset/Contents.json", assets / "AccentColor.colorset/Contents.json")
json.loads((assets / "AccentColor.colorset/Contents.json").read_text())
print("patched")
