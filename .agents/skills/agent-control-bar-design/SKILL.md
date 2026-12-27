---
name: agent-control-bar-design
description: Use when designing, implementing or reviewing Agent Control Bar’s native macOS panel, session rows, quota and MCP views, Settings or Usage windows, or when checking their screenshots. Exclude backend-only, release-only and unrelated web work.
---

# Review and change the macOS UI

1. Read [DESIGN.md](../../../DESIGN.md) from the project root and the affected view, its store, model and tests. Identify the user action, what must stay visible and which existing component owns it. Preserve unsaved work. Use the project's SwiftUI and AppKit conventions.
2. On macOS, capture the current panel in a fresh directory with `./tools/render-panel.sh build/panel-before`. For another surface, use its own isolated renderer or an authorized preview of the actual window. A panel image verifies only the panel. Keep private sessions, account files and hooks out of fixtures.
3. Reuse the theme, layout model and native controls. Keep the status readable when a name is long. Keep a question distinct from a blocking approval. Include a way back from errors and missing destinations. Add a synthetic scene to `tools/panel-preview/PanelPreview.swift` if the changed state is missing.
4. Render again with `./tools/render-panel.sh build/panel-after`. Open the actual PNGs in both appearances. Compare like-for-like at 280, 300, 340 and 420 pt for live rows. Inspect the affected edge cases, including zero and near-zero quota, a capped list, no window, no data, checking, authorization and failure. Check alignment, contrast, whitespace, legibility, selection, clipping and accessible control names against the design document.
5. Correct each defect and repeat the affected checks. Run the model and build commands from `.github/workflows/ci.yml` for changed Swift paths. Report the verified behavior, image locations and any unverified interactions. A successful build alone cannot establish visual quality. When macOS is unavailable, state that rendering remains unverified.
