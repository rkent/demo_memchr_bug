# memchr(str, '\0', SIZE_MAX) returns NULL: Visual C++ runtime AVX2 memchr, and ROS 2's rcutils_strdup

This repository shows a bug in the AVX2 `memchr` of the Visual C++ runtime
(`vcruntime140.dll` 14.52.37029), and how it crashes ROS 2 nodes.

## The bug

`memchr(s, c, n)` returns NULL, although `c` is in `s`, when `s + n` wraps around the address space.
For example, `n = SIZE_MAX` does this.

On Windows Server 2025, `vcruntime140.dll` exports `memchr` through function override thunks
(section `fothk`), and Windows picks a variant for the CPU when it loads the DLL:

| OS | CPU | memchr that runs | `memchr(s, '\0', SIZE_MAX)` |
|---|---|---|---|
| Windows Server 2025 | AMD EPYC 7763 | `VCRUNTIME140.dll+0x1d4f0` (AVX2) | **NULL for strings of 64 or more characters** |
| Windows Server 2025 | AMD EPYC 9V74 | `+0x1d690` (AVX-512) | right |
| Windows Server 2025 | Intel Xeon 8370C, 6973P-C | `+0x1c8f0` (SSE2) | right |
| Windows Server 2022 | AMD EPYC 7763, 9V74, 9V45 | `+0x1c8f0` (SSE2) | right |

For counts of 0x41 or more, the AVX2 variant computes its last block as `s + n - 32`. When that
wraps below `s`, it skips its main loop, looks at no more than the first two 32-byte blocks, and
returns NULL.

## How it crashes ROS 2

- ROS 2's `rcutils_strdup(str)` calls `rcutils_strndup(str, SIZE_MAX)`, which finds the string's
  end with `memchr(str, '\0', SIZE_MAX)`.
- When that returns NULL, `rcutils_strndup` takes the length to be `SIZE_MAX`, allocates 0 bytes and
  copies `SIZE_MAX` bytes.
- `rcl` copies the path after `--params-file` with `rcutils_strdup`. So on an affected machine,
  every ROS 2 node started with a parameters file crashes in `rclcpp::init()`, with 0xC0000005 (or
  0xC0000374, heap corruption). `ros2 launch` passes parameters that way.

## Why memchr(s, 0, SIZE_MAX)

`memchr(s, c, n)` searches the first `n` bytes at `s` for the byte `c`, and returns a pointer to
the first match, or NULL. `memchr(s, 0, SIZE_MAX)` uses it to find a string's terminating NUL with
no limit on the search, so that `p - s` is the string's length, as `strlen(s)` would give.

rcutils does this to share one function:

- `rcutils_strndup(str, max_length)` copies strings that may not be NUL-terminated. It finds the
  length with `memchr(str, '\0', max_length)`, which never looks past `max_length` bytes.
- `rcutils_strdup` reuses it for ordinary strings, passing `SIZE_MAX` to mean "no bound".

This relies on memchr stopping at the first match. A vectorized memchr that first computes the end
of the region, `s + n`, breaks on it:

- with `n = SIZE_MAX`, `s + n` wraps past the top of the address space to `s - 1`;
- the AVX2 variant above computes its last block as `s + n - 32`, which wraps to about `s - 33`.
  It therefore treats the region as less than two blocks long, checks up to 64 bytes, and returns
  NULL.

The SSE2 variant counts down the remaining length instead of comparing addresses, so a huge `n`
does no harm there.

A caller that knows it has a NUL-terminated string can use `strlen(s)`. A caller with a buffer of
`len` bytes that may not be terminated can pass `len`. Either way `s + n` never goes past the end
of real memory, and every variant gives the right answer.

## Is it a bug in memchr? Has it been seen before?

- **The standard.** The C standard says memchr searches "the initial n characters of the object
  pointed to by s". Read strictly, the object must have `n` bytes, so `memchr(s, 0, SIZE_MAX)` on a
  short string is arguably undefined behaviour, though the match comes long before any missing
  byte. That is the view in a 2024 gnulib discussion of integer overflows in memchr: clamping the
  count to avoid the overflow "still violates the specification"
  ([1](https://www.mail-archive.com/bug-gnulib@gnu.org/msg47213.html),
  [2](https://www.mail-archive.com/bug-gnulib@gnu.org/msg47385.html)). The opposing view is that
  memchr stops at the first match, so the bytes after it are never read. The standards say so
  explicitly. Since C11, the same paragraph adds: "The implementation shall behave as if it reads
  the characters sequentially and stops as soon as a matching character is found" (C11 §7.24.5.1,
  C23 §7.26.5.2, checked in drafts N1570 and N3096). POSIX.1-2024 has the same sentence for bytes,
  and POSIX.1-2017 says "byte by byte". So a count past the end of the object is allowed as long as
  the match is within it.
- **The same overflow elsewhere.** In 2021 glibc fixed the same kind of overflow in its x86 SSE2 and
  AVX2 `wmemchr` and `wcsnlen`, rewriting `(ptr + count) - 16` to avoid the wrap
  ([patch](https://sourceware.org/pipermail/libc-alpha/2021-June/127460.html),
  [related](https://sourceware.org/pipermail/libc-alpha/2021-June/127461.html)). glibc's
  `memrchr_avx2` had a related wraparound bug, found by formal verification
  ([Zellic](https://www.zellic.io/blog/x86-formal-verification-memrchr/)).
- **No earlier report found.** As of December 2026, searches found no report of this bug in the
  Visual C++ runtime's memchr, nothing describing the `fothk` function overrides, and no rcutils
  issue about it.

Several things make it easy to miss:

- It only fires when `s + n` wraps. Ordinary calls, with a count that fits the buffer, work on
  every variant.
- It needs a recent runtime (14.5x), on an OS that substitutes the AVX2 variant (Windows Server
  2025; possibly recent Windows 11), on a CPU with AVX2 but not AVX-512 (such as the EPYC 7763).
- What a program sees is a crash in memcpy, or heap corruption, not a wrong answer from memchr. On
  pools of cloud machines with mixed CPUs, the failures look random.

## The demos

| File | Needs | Shows |
|---|---|---|
| `memchr_demo.c` | the C runtime only | `memchr(str, '\0', SIZE_MAX)` for every alignment, lengths 0 to 300, and NULs near a page boundary. It counts the calls that don't return the NUL, and never crashes. It also prints the CPU and the module and offset of the code `memchr` and `memcpy` reach. |
| `memchr_wrap.c` | the C runtime only | the shortest reproduction, 15 lines: a single `memchr(buffer, '\0', SIZE_MAX)` with the NUL at offset 100. It prints what memchr returned and what it should have, and exits 1 if they differ. |
| `strdup_demo.c` | rcutils | `rcutils_strdup` on heap strings of 1 to 300 characters. Crashes if the bug is in reach. |
| `talker-loop.ps1` | a ROS 2 install | starts `demo_nodes_cpp`'s talker 50 times with `--params-file`, and reports the starts that crash. |

The workflow `.github/workflows/demo.yml`, started by hand, runs all four on `windows-2025` and
`windows-2022`, using the ROS 2 Jazzy binary release and the pixi environment in `pixi.toml`.
GitHub assigns runners with different CPUs, so a run may need repeating before it lands on an
affected one. Each job prints its CPU.

To build and run them yourself:

```
cl /O2 /MD memchr_demo.c
memchr_demo.exe

cl /O2 /MD memchr_wrap.c
memchr_wrap.exe

call windows-env.bat C:\pixi_ws C:\pixi_ws\ros2-windows
cl /O2 /MD strdup_demo.c /I C:\pixi_ws\ros2-windows\include\rcutils ^
  /link /LIBPATH:C:\pixi_ws\ros2-windows\lib rcutils.lib
strdup_demo.exe
pwsh -File talker-loop.ps1 C:\pixi_ws\ros2-windows 50
```

Use `/MD`, the runtime DLLs: with `/MT`, the static library's SSE2 memchr runs, which works.

## Results

On the `windows-2025` runner with an AMD EPYC 7763 (image `win25-vs2026` 20261207.335,
`vcruntime140.dll` 14.52.37029.0):

- `memchr_demo`: 32,564 of 38,829 calls returned NULL, for every string of 64 or more characters.
- `memchr_wrap`: `memchr returned 0000000000000000, expected 00007FF78C3D3104`.
- `strdup_demo`: crashed with 0xC0000005.
- talker with `--params-file`: 50 of 50 starts crashed with 0xC0000005.

The `memchr_demo` count varies a little from run to run: 32,557 to 32,565 so far.

On every other runner tried, all of them passed, including `windows-2022` on an EPYC 7763.
