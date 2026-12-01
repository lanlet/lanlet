param([string]$Dart = 'dart', [string]$Output = "$PSScriptRoot\..\..\build\desktop-windows")
$ErrorActionPreference='Stop'
$root=(Resolve-Path "$PSScriptRoot\..\..").Path
New-Item -ItemType Directory -Force $Output | Out-Null
$Output=(Resolve-Path $Output).Path
$work=Join-Path (Split-Path -Parent $Output) ('.desktop-build-' + [Guid]::NewGuid().ToString('N'))
$bundle=Join-Path $work (Split-Path -Leaf $Output)
New-Item -ItemType Directory -Force "$bundle\desktop" | Out-Null
try {
Push-Location "$root\core"
try {
  & $Dart pub get
  if ($LASTEXITCODE -ne 0) { throw 'dart pub get failed' }
  & $Dart compile exe bin\lanlet.dart -o "$bundle\lanlet.exe"
  if ($LASTEXITCODE -ne 0) { throw 'Dart compilation failed' }
} finally { Pop-Location }
$csc="$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$refs=@('/r:System.Windows.Forms.dll','/r:System.Drawing.dll','/r:System.Web.Extensions.dll','/r:System.Security.dll','/r:System.Management.dll')
& $csc /nologo /target:winexe /platform:x64 @refs "/win32icon:$PSScriptRoot\lanlet.ico" "/out:$bundle\Lanlet.Tray.exe" "$PSScriptRoot\Lanlet.cs"
if ($LASTEXITCODE -ne 0) { throw 'Tray compilation failed' }
& $csc /nologo /target:exe /platform:x64 @refs "/win32icon:$PSScriptRoot\lanlet.ico" "/out:$bundle\desktop\Lanlet.Native.exe" "$PSScriptRoot\Lanlet.cs"
if ($LASTEXITCODE -ne 0) { throw 'Native helper compilation failed' }
Push-Location $root
try {
  & $Dart tools\stage-desktop.dart windows $root $bundle
  if ($LASTEXITCODE -ne 0) { throw 'Desktop asset staging failed' }
} finally { Pop-Location }
# Explicit slash-normalized entries work with Windows Explorer and standard ZIP tools.
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archivePath=Join-Path $work 'desktop-windows.zip'
$stream=[IO.File]::Open($archivePath,[IO.FileMode]::CreateNew)
$archive=[IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Create,$false)
try {
  Get-ChildItem -LiteralPath $bundle -Recurse -File | ForEach-Object {
    $name=$_.FullName.Substring($bundle.Length+1).Replace('\','/')
    [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$_.FullName,$name,[IO.Compression.CompressionLevel]::Optimal) | Out-Null
  }
} finally { $archive.Dispose(); $stream.Dispose() }
# Retain the traditional unpacked build without deleting unrelated caller files.
Get-ChildItem -LiteralPath $bundle | Copy-Item -Destination $Output -Recurse -Force
$finalArchive="$Output.zip"
if (-not ('LanletAtomicFile' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class LanletAtomicFile {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
  static extern bool MoveFileEx(string source, string destination, int flags);
  public static void Replace(string source, string destination) {
    const int ReplaceExisting = 0x1, WriteThrough = 0x8;
    if (!MoveFileEx(source, destination, ReplaceExisting | WriteThrough))
      throw new Win32Exception(Marshal.GetLastWin32Error());
  }
}
'@
}
[LanletAtomicFile]::Replace($archivePath,$finalArchive)
} finally {
  Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
