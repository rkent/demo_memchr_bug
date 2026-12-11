rem Set up, in the calling shell, a pixi environment, Visual Studio's x64 tools and a ROS 2 binary
rem release, as the ROS 2 Windows install instructions have them. Give the pixi project directory
rem and the ROS 2 directory:
rem   call windows-env.bat C:\pixi_ws C:\pixi_ws\ros2-windows
rem The ROS 2 release's Python tools start Python from C:\pixi_ws\.pixi\envs\default, so the pixi
rem project must be C:\pixi_ws.
if "%~2"=="" (echo Give the pixi project directory and the ROS 2 directory & exit /b 2)
pixi shell-hook --manifest-path "%~1\pixi.toml" -s cmd > "%TEMP%\pixi_hook.bat" || exit /b 1
call "%TEMP%\pixi_hook.bat"
del "%TEMP%\pixi_hook.bat"

rem The newest Visual Studio with the x64 C++ tools
set "VS_DIR="
for /f "usebackq delims=" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VS_DIR=%%i"
if "%VS_DIR%"=="" (echo No Visual Studio with the x64 C++ tools & exit /b 1)
call "%VS_DIR%\VC\Auxiliary\Build\vcvarsall.bat" x64 || exit /b 1
call "%~2\setup.bat" || exit /b 1
