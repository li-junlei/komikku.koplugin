param([string]$Ndk = "$env:USERPROFILE\AppData\Local\Android\Sdk\ndk\26.1.10909125")
$ErrorActionPreference = 'Stop'
$bin = Join-Path $Ndk 'toolchains\llvm\prebuilt\windows-x86_64\bin'
& "$bin\clang.exe" --target=armv7-linux-gnueabi -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=softfp -O3 -fPIC -ffreestanding -nostdlib -shared -fuse-ld=lld "-Wl,--no-undefined,--hash-style=both,-s" "$PSScriptRoot\voyage.c" -o "$PSScriptRoot\..\km_voyage.so"
if ($LASTEXITCODE) { throw 'ARM build failed' }
