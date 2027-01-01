# 0076 — Transparent swapchains

**Status:** Accepted (2026-12-22), asked for by Osmium, whose own title bar
needs rounded window corners. Names are final (docs/naming.md), the
owner's choice.

## Context

ADR 0056 made swapchains opaque and deferred transparent windows, noting
that tools are a valid use for them.

## Decision

- **`SwapchainDesc::transparent`**, off by default. The window is
  composited with what's behind it by its images' alpha. Colors are
  premultiplied by the alpha, the one mode every API has.
- **`GraphicsDevice::supportsTransparentSwapchain(window)`** says whether a
  window can have one, as it depends on the window as well as the device.
  Asking for one that isn't supported fails with `Unsupported`; it's never
  silently opaque.
- It's fixed at creation: `reconfigure` and `resize` keep it. The window
  has to be created for it too (an X11 visual with alpha, no opaque region
  on Wayland), which is the windowing library's part.

| | Mapping |
|---|---|
| Vulkan | `VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR`, if the surface has it |
| Metal | `CAMetalLayer.opaque = NO`; `R10G10B10A2Unorm` is refused (below) |
| D3D12 | Not yet: always unsupported |

D3D12 can do it, with `CreateSwapChainForComposition` and DirectComposition,
but at the cost listed in ADR 0056. It waits until something needs it.

## Consequences

- An opaque swapchain is created exactly as before.
- The compositor has to blend the window, and can't skip what's behind it
  or scan the window out directly.
- Tests: the null backend's cover the field and the query. No backend test
  opens a window, so it's tried by hand, in Osmium and on an M4 (below).

## On an M4 (2027-01-01)

A swapchain window over one of a known color, with the blended result read
back, on macOS 26.6.1:

| Format | Result |
|---|---|
| `B8G8R8A8Unorm`, also through its sRGB view and after a resize | blends |
| `R16G16B16A16Float` | blends |
| `R10G10B10A2Unorm` | always opaque |

Blended colors match a transparent AppKit window's to within 3 of 255. macOS
ignores the alpha of an `RGB10A2Unorm` layer without Slag too, in SDR and
with HDR10's color space, so `createSwapchain` and `reconfigure` refuse that
format with `Unsupported` for a transparent swapchain.
`supportsTransparentSwapchain` stays true, as it takes only the window.

Rejected: a `BGR10A2Unorm` layer, which does blend. Its red and blue are
swapped, so it needs a new public pixel format, and 2 bits of alpha make
rough edges.
