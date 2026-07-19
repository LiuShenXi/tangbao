[CmdletBinding()]
param(
  [ValidateSet('tasks', 'clean', 'assembleApp', 'domainTests', 'all')]
  [string]$Task = 'all',
  [string]$DevEcoStudioHome = $env:DEVECOSTUDIO_HOME
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($DevEcoStudioHome)) {
  throw 'Pass -DevEcoStudioHome <DevEco Studio installation directory>.'
}

$studio = (Resolve-Path -LiteralPath $DevEcoStudioHome).Path
$requiredFiles = @(
  (Join-Path $studio 'jbr\bin\java.exe'),
  (Join-Path $studio 'tools\node\node.exe'),
  (Join-Path $studio 'tools\ohpm\bin\ohpm.bat'),
  (Join-Path $studio 'tools\hvigor\bin\hvigorw.bat'),
  (Join-Path $studio 'sdk\default\openharmony\toolchains\hdc.exe'),
  (Join-Path $studio 'sdk\default\sdk-pkg.json')
)

foreach ($file in $requiredFiles) {
  if (-not (Test-Path -LiteralPath $file)) {
    throw "DevEco Studio installation is incomplete: $file"
  }
}

# These values apply only to this PowerShell process and its child tools.
$env:DEVECO_SDK_HOME = Join-Path $studio 'sdk'
$env:NODE_HOME = Join-Path $studio 'tools\node'
$env:JAVA_HOME = Join-Path $studio 'jbr'
$env:PATH = @(
  (Join-Path $env:JAVA_HOME 'bin'),
  $env:NODE_HOME,
  (Join-Path $studio 'tools\ohpm\bin'),
  (Join-Path $studio 'tools\hvigor\bin'),
  (Join-Path $studio 'sdk\default\openharmony\toolchains'),
  $env:PATH
) -join ';'

$ohpm = Join-Path $studio 'tools\ohpm\bin\ohpm.bat'
$hvigor = Join-Path $studio 'tools\hvigor\bin\hvigorw.bat'

function Invoke-DevEcoCommand {
  param(
    [string]$Executable,
    [string[]]$Arguments
  )

  & $Executable @Arguments
  if ($LASTEXITCODE -ne 0) {
    throw "Command failed with exit code ${LASTEXITCODE}: $Executable $($Arguments -join ' ')"
  }
}

switch ($Task) {
  'tasks' {
    Invoke-DevEcoCommand -Executable $hvigor -Arguments @('tasks', '--no-daemon')
  }
  'clean' {
    Invoke-DevEcoCommand -Executable $hvigor -Arguments @('clean', '--no-daemon')
  }
  'assembleApp' {
    Invoke-DevEcoCommand -Executable $hvigor -Arguments @('assembleApp', '--no-daemon')
  }
  'domainTests' {
    Invoke-DevEcoCommand -Executable (Join-Path $studio 'tools\node\node.exe') -Arguments @('.\scripts\run-domain-contract-tests.mjs')
    Invoke-DevEcoCommand -Executable $hvigor -Arguments @('--mode', 'module', '-p', 'module=entry@ohosTest', 'assembleHap', '--no-daemon')
  }
  'all' {
    Invoke-DevEcoCommand -Executable $ohpm -Arguments @('install')
    Invoke-DevEcoCommand -Executable $hvigor -Arguments @('clean', '--no-daemon')
    Invoke-DevEcoCommand -Executable $hvigor -Arguments @('assembleApp', '--no-daemon')
  }
}
