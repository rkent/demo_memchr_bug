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

## The demos

| File | Needs | Shows |
|---|---|---|
| `memchr_demo.c` | the C runtime only | `memchr(str, '\0', SIZE_MAX)` for every alignment, lengths 0 to 300, and NULs near a page boundary. It counts the calls that don't return the NUL, and never crashes. It also prints the CPU and the module and offset of the code `memchr` and `memcpy` reach. |
| `strdup_demo.c` | rcutils | `rcutils_strdup` on heap strings of 1 to 300 characters. Crashes if the bug is in reach. |
| `talker-loop.ps1` | a ROS 2 install | starts `demo_nodes_cpp`'s talker 50 times with `--params-file`, and reports the starts that crash. |

The workflow `.github/workflows/demo.yml`, started by hand, runs all three on `windows-2025` and
`windows-2022`, using the ROS 2 Jazzy binary release and the pixi environment in `pixi.toml`.
GitHub assigns runners with different CPUs, so a run may need repeating before it lands on an
affected one. Each job prints its CPU.

To build and run them yourself:

```
cl /O2 /MD memchr_demo.c
memchr_demo.exe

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
- `strdup_demo`: crashed with 0xC0000005.
- talker with `--params-file`: 50 of 50 starts crashed with 0xC0000005.

On every other runner tried, all three passed.
