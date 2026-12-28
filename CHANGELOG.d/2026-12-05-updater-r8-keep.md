### Android child (Full) — the self-update check no longer crashes on release builds (#1537)
- R8 made the update manifest model abstract, so build 1517's update check crashed in `FullUpdatePolicy` and no phone could update itself. The model now has a keep rule.
- A JVM check fails the build if any class read by Moshi's reflective adapter has no R8 keep rule.
