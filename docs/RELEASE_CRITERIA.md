# V1.0 release criteria (not yet passed)

Target: iPhone 16 Pro, local-first, no paid SDK/server. Do not promote a build as production-ready merely because CI passes.

| Gate | Proposed acceptance criterion | Evidence |
| --- | --- | --- |
| Build | Release iphoneos build, all simulator unit tests, signed IPA installed and launched | CI logs + actual device |
| Scan | 30-minute room scan, 10 successive object scans; no crash or unrecoverable loss | device test records |
| Geometry | compare 0.5 m / 1 m / 3 m reference lengths, repeat each 5 times; record error and variance; establish supported accuracy before advertising it | physical measurements |
| Capture | explicit low-light/tracking warning, pause/resume or save partial result, safe cancellation | device |
| Assets | save/reopen/export, disk-full/interrupt recovery, rename/delete confirmation, legacy compatibility | tests + device |
| Rendering | solid/wire/point/color mode where supported; report frame pacing, peak memory and thermal state | Instruments or device logs |
| Color | calibrated real RGB sampling, view-angle/occlusion filtering and coverage reporting; never label vertex color as UV texture | reference scan comparison |
| Object | deliberate crop and preview before commit; no silent background-removal claims | device |
| Export | inspect geometry and units in at least two external tools; round-trip tests | fixture + desktop reader |
| Distribution | free personal signing and renewal explicitly documented; no keys or captured scan data in Git | signed device installation |

Known limitations: ARKit mesh is not survey-grade; small, shiny, transparent and moving objects can scan poorly. No production accuracy or performance claim without measured evidence. Track geometry, rendering, storage and capture separately. Preserve a previously successful build while iterating. No paid services without explicit authorization.
