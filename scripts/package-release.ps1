#requires -Version 5.1
<##
.SYNOPSIS
Copies one final Tangbao HAP into the ignored GitHub Release asset directory
and writes its SHA-256 companion file.

.DESCRIPTION
The script never signs a HAP and never accepts a source outside entry/build.
It requires an explicit source HAP or an explicit, unambiguous Debug/Release
auto-selection. A device-installation package requires a local Huawei
signature verification acknowledgement; an unsigned-named input is rejected
for that route.
##>
[CmdletBinding(DefaultParameterSetName = 'Plan')]
param(
  [Parameter(ParameterSetName = 'Explicit')]
  [ValidateNotNullOrEmpty()]
  [string]$SourceHap,

  [Parameter(Mandatory = $true, ParameterSetName = 'Explicit')]
  [ValidateSet('Debug', 'Release')]
  [string]$BuildMode,

  [Parameter(Mandatory = $true, ParameterSetName = 'Automatic')]
  [ValidateSet('Debug', 'Release')]
  [string]$SelectFinalBuild,

  [ValidateSet('SimulatorOnly', 'HuaweiDevice')]
  [string]$DistributionTarget = 'SimulatorOnly',

  [switch]$HuaweiSignatureVerified,

  [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\release-artifacts'),

  [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ArtifactName = 'Tangbao-v1.0.0-release.hap'

function Get-NormalizedPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path
  )

  return [System.IO.Path]::GetFullPath($Path)
}

function Assert-PathWithin {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Candidate,
    [Parameter(Mandatory = $true)]
    [string]$Root,
    [Parameter(Mandatory = $true)]
    [string]$Label
  )

  $rootFull = (Get-NormalizedPath -Path $Root).TrimEnd('\', '/')
  $candidateFull = Get-NormalizedPath -Path $Candidate
  $prefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar

  if (-not $candidateFull.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "$Label must remain below the repository-controlled path."
  }

  return $candidateFull
}

function Get-RelativeDisplayPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    [string]$Root
  )

  $fullPath = Get-NormalizedPath -Path $Path
  $fullRoot = (Get-NormalizedPath -Path $Root).TrimEnd('\', '/')
  if ($fullPath.StartsWith($fullRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    return $fullPath.Substring($fullRoot.Length).TrimStart('\', '/')
  }

  return $fullPath
}

$repositoryRoot = Get-NormalizedPath -Path (Join-Path $PSScriptRoot '..')
$buildRoot = Join-Path $repositoryRoot 'entry\build'
$outputRoot = Assert-PathWithin -Candidate $OutputDirectory -Root $repositoryRoot -Label 'OutputDirectory'

if ([string]::IsNullOrWhiteSpace($SourceHap) -and [string]::IsNullOrWhiteSpace($SelectFinalBuild)) {
  if ($DryRun) {
    Write-Output 'DRY RUN PASSED: no artifact was selected or created.'
    Write-Output 'Choose -SourceHap <entry/build HAP> -BuildMode Debug|Release or -SelectFinalBuild Debug|Release for a packaging run.'
    return
  }

  throw 'Choose -SourceHap <entry/build HAP> -BuildMode Debug|Release or -SelectFinalBuild Debug|Release.'
}

if (-not (Test-Path -LiteralPath $buildRoot -PathType Container)) {
  throw 'The final build output directory does not exist. Build the HAP before packaging it.'
}

if (-not [string]::IsNullOrWhiteSpace($SelectFinalBuild)) {
  $modePattern = '(?i)(^|[\\/_.-])' + [regex]::Escape($SelectFinalBuild) + '([\\/_.-]|$)'
  $candidates = @(
    Get-ChildItem -LiteralPath $buildRoot -Filter '*.hap' -File -Recurse |
      Where-Object { $_.FullName -match $modePattern }
  )

  if ($candidates.Count -ne 1) {
    throw "Automatic $SelectFinalBuild selection requires exactly one mode-labelled HAP below entry/build; pass -SourceHap explicitly instead."
  }

  $SourceHap = $candidates[0].FullName
  $resolvedBuildMode = $SelectFinalBuild
} else {
  $resolvedBuildMode = $BuildMode
}

if (-not (Test-Path -LiteralPath $SourceHap -PathType Leaf)) {
  throw 'The selected source HAP does not exist.'
}

$sourceItem = Get-Item -LiteralPath $SourceHap -Force
if ($sourceItem.PSIsContainer -or $sourceItem.Extension -ine '.hap') {
  throw 'SourceHap must name a HAP file.'
}

$sourcePath = Assert-PathWithin -Candidate $sourceItem.FullName -Root $buildRoot -Label 'SourceHap'
$targetHap = Assert-PathWithin -Candidate (Join-Path $outputRoot $ArtifactName) -Root $repositoryRoot -Label 'Release asset'
$targetHash = Assert-PathWithin -Candidate ($targetHap + '.sha256') -Root $repositoryRoot -Label 'Checksum asset'

if ($DistributionTarget -eq 'HuaweiDevice') {
  if (-not $HuaweiSignatureVerified) {
    throw 'HuaweiDevice distribution requires -HuaweiSignatureVerified after local Huawei signature verification.'
  }

  if ($sourceItem.Name -match '(?i)unsigned') {
    throw 'An unsigned-named HAP must never be packaged as HuaweiDevice distribution.'
  }
} elseif ($HuaweiSignatureVerified) {
  throw '-HuaweiSignatureVerified is valid only with -DistributionTarget HuaweiDevice.'
}

Write-Output ("Selected source: {0}" -f (Get-RelativeDisplayPath -Path $sourcePath -Root $repositoryRoot))
Write-Output ("Selected build mode: {0}" -f $resolvedBuildMode)
Write-Output ("Distribution target: {0}" -f $DistributionTarget)
Write-Output ("Release asset: {0}" -f (Get-RelativeDisplayPath -Path $targetHap -Root $repositoryRoot))

if ($DistributionTarget -eq 'SimulatorOnly') {
  Write-Output 'SimulatorOnly does not make any physical-device installation claim.'
} else {
  Write-Output 'HuaweiDevice is an operator acknowledgement after Huawei tooling verification; this script does not create or verify signatures.'
}

if ($DryRun) {
  Write-Output 'DRY RUN PASSED: no artifact or checksum was written.'
  return
}

if ((Test-Path -LiteralPath $targetHap -PathType Leaf) -or (Test-Path -LiteralPath $targetHash -PathType Leaf)) {
  throw 'The versioned release asset already exists. Refusing to overwrite a release candidate.'
}

New-Item -ItemType Directory -Path $outputRoot -Force | Out-Null
$temporaryHap = $targetHap + '.partial'
$temporaryHash = $targetHash + '.partial'

if ((Test-Path -LiteralPath $temporaryHap -PathType Leaf) -or (Test-Path -LiteralPath $temporaryHash -PathType Leaf)) {
  throw 'A prior partial packaging file exists. Inspect and remove it manually before retrying.'
}

[System.IO.File]::Copy($sourcePath, $temporaryHap, $false)
$checksum = (Get-FileHash -LiteralPath $temporaryHap -Algorithm SHA256).Hash.ToUpperInvariant()
$checksumLine = '{0}  {1}{2}' -f $checksum, $ArtifactName, [Environment]::NewLine
[System.IO.File]::WriteAllText($temporaryHash, $checksumLine, [System.Text.Encoding]::ASCII)
[System.IO.File]::Move($temporaryHap, $targetHap)
[System.IO.File]::Move($temporaryHash, $targetHash)

Write-Output ("PACKAGED: {0}" -f (Get-RelativeDisplayPath -Path $targetHap -Root $repositoryRoot))
Write-Output ("SHA-256: {0}" -f (Get-RelativeDisplayPath -Path $targetHash -Root $repositoryRoot))
