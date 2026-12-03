"""Apply SideKick's per-app signing settings and foreign-link forwarding to pinned vendor sources."""
from pathlib import Path
import sys

root = Path(sys.argv[1])


def edit(relative, old, new):
    path = root / relative
    source = path.read_text(encoding="utf-8")
    if source.count(old) != 1:
        raise SystemExit(f"Expected one integration anchor in {relative}: {old!r}")
    path.write_text(source.replace(old, new), encoding="utf-8")


edit("SideStore/DeepLinks/URLHandler.swift",
     "        if SideKickIncomingIPA.handle(url) { return true }\n",
     "        if SideKickIncomingIPA.handle(url) { return true }\n"
     "        if SideKickForeignLink.handle(url) { return true }\n")
edit("SideStore/Core/Operations/PipelineOperations/ResignAppOperation.swift",
     "        try InfoPlistParser(dictionary: infoDictionary).write(to: appBundle.infoPlistURL)\n",
     "        SideKickAppSettings.applySigningOverrides(to: &infoDictionary, appBundleIdentifier: self.context.bundleIdentifier)\n"
     "        try InfoPlistParser(dictionary: infoDictionary).write(to: appBundle.infoPlistURL)\n")
