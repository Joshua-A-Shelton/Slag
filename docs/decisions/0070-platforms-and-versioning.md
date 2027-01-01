# 0070 — Platforms, CPU architectures, versioning

**Status:** Accepted (2026-10-23). `Version.h` names are final
(docs/naming.md).

## Platforms

| | |
|---|---|
| Windows | Windows 10 and 11; D3D12 and Vulkan. Minimum Windows 10 version: whatever the pinned Agility SDK release supports. |
| Linux | Vulkan, on drivers meeting the baseline (Mesa 26.2+ RADV/ANV, NVIDIA 610+). Xlib, XCB, Wayland windows (ADR 0055). |
| Compilers | MSVC (current Visual Studio), Clang 17+, GCC 13+. |
| macOS (from 0.3.0) | macOS 26+ on Apple silicon; Metal 4 (ADR 0074). |
| Out of scope | Intel Macs, Android, iOS. Consoles are out of tree. |

## CPU architectures

- **x64:** supported and tested on both operating systems.
- **ARM64:** must compile; not supported or tested in v1, except on macOS
  (ADR 0074). Whether ARM64 Linux drivers meet the baseline is an open
  check. No x86-only code without a portable fallback.
- **Windows on ARM:** not supported yet, but not ruled out: it waits for GPU
  drivers with Shader Model 6.8. On a Snapdragon X laptop (Adreno X1-85,
  2027-01-01), every test passed on WARP except two that crash in it. The
  GPU isn't listed: driver 31.0.187.1 has no Shader Model 6.8. That is the
  first thing Slag checks, so the rest of the baseline is unknown there.
  Tests for such a machine are built on an x64 PC
  (`tools/make-windows-arm64-tests.ps1`).
- **32-bit:** cut (64-bit pointers and GPU addresses assumed).
- **Big-endian:** cut.

## Versioning

- Semantic versioning. Before 1.0, minor releases may break the API; from
  1.0, only major releases.
- The CMake `project(VERSION ...)` is the single source; it generates
  `slag/Version.h`:

  ```cpp
  #define SLAG_VERSION_MAJOR 0
  #define SLAG_VERSION_MINOR 1
  #define SLAG_VERSION_PATCH 0
  #define SLAG_VERSION ((SLAG_VERSION_MAJOR << 22) | (SLAG_VERSION_MINOR << 12) | SLAG_VERSION_PATCH)
  ```

  Same packing as Vulkan's version encoding, so versions compare with `<`.
- No runtime version function (static library: headers and library always
  match).
- No stable ABI (ADR 0010).
- From 1.0: APIs are `[[deprecated]]` for at least one minor release before
  removal in the next major.
- `CHANGELOG.md` from the first tagged release.

## Restarted at 0.x (2027-01-01)

Slag was tagged 1.0.0 on 2026-10-24, too early: the API kept changing, and
Metal needed breaking changes. With no known users outside the owner's
projects, the 1.x tags were removed and the versions renumbered. 1.0 comes
when the API has settled. "v1" and "1.0" in older notes mean that first
release, now 0.1.0.

| Old | New | Commit |
|---|---|---|
| 1.0.0 | 0.1.0 | `b5341a5` |
| 1.0.1 | 0.1.1 | `195ffb3` |
| 1.0.2 | 0.1.2 | `0fae93f` |
| 1.1.0 | 0.2.0 | `8a2562f` |
| 1.1.1 | 0.2.1 | `d423e7e` |
| 1.1.2 | 0.2.2 | `7152b5d` |
