param([string]$LegacyData='', [string]$EditionAssets='')
$ErrorActionPreference='Stop'
$root=(Resolve-Path "$PSScriptRoot\..").ProviderPath
$work=Join-Path ([IO.Path]::GetTempPath()) ('lanlet-activation-tests-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
try {
    $csc="$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
    & $csc /nologo /target:exe /platform:x64 /main:WindowsActivationTests /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll /r:System.Security.dll /r:System.Management.dll "/out:$work\tests.exe" "$root\desktop\windows\Lanlet.cs" "$PSScriptRoot\windows-activation.cs"
    if($LASTEXITCODE -ne 0) { throw 'Native regression compilation failed' }
    if($LegacyData -and $EditionAssets) { & "$work\tests.exe" $LegacyData $EditionAssets }
    else { & "$work\tests.exe" }
    if($LASTEXITCODE -ne 0) { throw 'Native activation regression failed' }
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
