# 0074 — Metal 4 backend

**Status:** Accepted (2026-12-07); in development on the `metal` branch,
shipping with Slag 2.0. Builds on the findings in ADR 0073 and amends
ADR 0070 and CLAUDE.md §3 for 2.0. Names are final (docs/naming.md).

## Decision

- **Platform:** macOS 26 and later on Apple silicon (Apple GPU family 7,
  M1 and later), through the Metal 4 API (`MTL4CommandQueue`,
  `MTL4CommandBuffer`, `MTL4ComputeCommandEncoder`, ...). Intel Macs, iOS
  and iPadOS stay out of scope; so does the pre-Metal 4 API.
- **CPU:** ARM64 becomes a supported architecture on macOS (ADR 0070 keeps
  it compile-only elsewhere).
- **Binding:** Objective-C++ (`.mm`) calling Metal directly, compiled with
  ARC only when `SLAG_BACKEND_METAL` is on. No new dependency (ADR 0061);
  metal-cpp was rejected because it is one, and it lags new Metal 4 APIs.
- **Shaders:** `ShaderFormat::Metallib`, compiled ahead of time from the
  same Slang source through Slang's Metal target and Apple's `metal`
  toolchain. `slag_add_shader` builds metallibs on macOS only. MSL source
  compiled at pipeline creation was rejected: slower pipeline creation
  than the other backends.
- **Shader contract:** the slot accessors of ADR 0073 (`slag.slang`):
  `heapResource<T>` / `heapSampler<T>` read entries of the two heaps,
  which the Metal backend keeps as GPU buffers of 8-byte entries.
  `buffer(0)` holds the push constants, `buffer(1)` the root constant
  buffer, `buffer(2)` the two heap addresses.
- **Windows:** `WindowKind::MetalLayer`; `NativeWindow::window` holds the
  `CAMetalLayer*` the app renders to. Slag never touches AppKit.
- **API changes go into 2.0 together.** Metal has no multi-draw or
  GPU-count indirect and a stricter split render pass rule (ADR 0073). The
  capabilities for indirect, a portable GPU-driven commands object, and
  the split-pass tightening on every backend land in one 2.0 release with
  the backend, not in 1.x.

## Names

| Name | What |
|---|---|
| `Backend::Metal` | Backend value 2 |
| `ShaderFormat::Metallib` | Compiled Metal libraries |
| `WindowKind::MetalLayer` | A `CAMetalLayer*` in `NativeWindow::window` |
| `MetalOptions`, `BackendOptions::metal` | Backend options; empty |
| `SLAG_BACKEND_METAL` | CMake option, default on for Apple platforms |
| `src/metal/Metal*.mm`, `slag::metal` | Backend sources and namespace |
| `slag/native/Metal.h` | Interop header (ADR 0071); Objective-C++ only |

## Progress

- **2026-12-07, scaffold:** `SLAG_BACKEND_METAL`, the public enum values,
  and a backend that registers itself and lists Metal 4 devices with their
  info, unified memory and maximum buffer size. Every other entry point
  fails with `Unsupported` (`src/metal/MetalNotImplemented.mm`), starting
  with `initializeDevice`. Not yet: `slag/native/Metal.h`, metallib output
  from `slag_add_shader`, `slag.slang`, a sample window path. CI builds it
  on `macos-26`; nothing has run on Apple silicon.

## Testing

Hosted macOS runners have no Metal 4 (ADR 0073, "Hosted runners"): CI
builds the backend and runs the GPU-free tests there. Backend tests and
samples run by hand on Apple silicon, as Vulkan's do on real GPUs
(CLAUDE.md §12).
