# 0046 — Render passes

**Status:** Accepted (2026-10-23). Names are placeholders.

`beginRendering(desc)` / `endRendering()`: D3D12 `BeginRenderPass` /
`EndRenderPass`; Vulkan `vkCmdBeginRendering` / `vkCmdEndRendering`.

## Per attachment

| Setting | Slag |
|---|---|
| Load | Load, Clear, Discard |
| Store | Store, Discard, Resolve |
| Clear value | float4 color; float depth + 8-bit stencil |
| Resolve | color average only, into another attachment view |
| Depth attachment | read-only depth flag, read-only stencil flag (ADR 0035) |

## Pass-wide

- No render area: always the full attachment (D3D12 has none); Vulkan
  `renderArea` is the full extent. Use scissors to restrict.
- Layer count derived from the attachment views.
- D3D12 `ALLOW_UAV_WRITES` is always set.
- **Splitting a pass across command lists** is supported: suspend at the end
  of one list, resume in the next (D3D12 `SUSPENDING_PASS` /
  `RESUMING_PASS`; Vulkan suspending/resuming flags). The lists must be
  submitted consecutively in the same submit (validated). A list that
  resumes a pass may begin later passes, but none of them may suspend
  (added 2026-12-08 for Metal, ADRs 0073, 0074; validated).
- **No copy or compute work, or barriers, after a resumed pass** (added
  2027-01-01 for Metal; validated): once a list's resumed pass ends, the
  list can't copy, dispatch, write timestamps outside a pass, resolve
  queries, or record barriers. Put those in a later list, which may be in
  the same submit. Metal faults on any compute encoder after a resumed pass
  in the same command buffer (seen on an M4, macOS 26.6.1; ADR 0074), and a
  barrier for later command buffers needs one. Rejected: starting another
  native command buffer behind the user's back, which complicates
  `native()`.

## Rules

- Attachments must already be in the render-target / depth-write /
  depth-read layout when the pass begins; users transition them with
  barriers.
- Inside a pass: graphics state, draws, debug labels, queries only. No
  barriers, copies, standalone clears, or dispatches.
- Draws outside a pass are not allowed.
- All validated.

## Cut

NoAccess/None load and store ops; depth, stencil, and integer resolves;
render area.
