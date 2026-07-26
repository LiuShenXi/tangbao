#requires -Version 5.1
<##
.SYNOPSIS
Runs a sanitized pre-release repository scan without printing secret content.

.DESCRIPTION
Only category/count information is emitted. Build output, diagnostics, local
configuration, and Codex connection profiles are excluded deliberately because
they are local-only material and must not be inspected or reported by a
repository release scan.
##>
[CmdletBinding()]
param(
  [string]$RepositoryRoot = (Join-Path $PSScriptRoot '..'),
  [string]$ReportPath = (Join-Path $PSScriptRoot '..\release-artifacts\security-scan.txt'),
  [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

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
    throw "$Label must remain inside the repository."
  }

  return $candidateFull
}

function Get-RelativePath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Path,
    [Parameter(Mandatory = $true)]
    [string]$Root
  )

  $fullPath = Get-NormalizedPath -Path $Path
  $fullRoot = (Get-NormalizedPath -Path $Root).TrimEnd('\', '/')
  return $fullPath.Substring($fullRoot.Length).TrimStart('\', '/')
}

function Test-ExcludedPath {
  param(
    [Parameter(Mandatory = $true)]
    [string]$RelativePath
  )

  $normalized = $RelativePath.Replace('\', '/').ToLowerInvariant()
  if ($normalized -match '(^|/)(build|logs|node_modules|oh_modules|\.git|\.hvigor|\.ohos)(/|$)') {
    return $true
  }

  if ($normalized -match '(^|/)(\.codex|\.codex-vscode)(/|$)') {
    return $true
  }

  $leaf = [System.IO.Path]::GetFileName($normalized)
  return $leaf -match '^(local\.properties(\..*)?|connection\.json|auth\.json)$' -or
    $leaf -like '*.local.json' -or $leaf -like '*.local.json5' -or
    $leaf -like '*.log' -or $leaf -like '*.hilog'
}

function Test-BinaryExtension {
  param([string]$Extension)

  return @('.hap', '.har', '.png', '.jpg', '.jpeg', '.gif', '.webp', '.ico', '.zip', '.jar', '.class', '.so', '.dll', '.exe', '.p12', '.pfx', '.jks', '.keystore') -contains $Extension.ToLowerInvariant()
}

$repositoryRoot = Get-NormalizedPath -Path $RepositoryRoot
if (-not (Test-Path -LiteralPath $repositoryRoot -PathType Container)) {
  throw 'RepositoryRoot does not exist.'
}

$reportPath = Assert-PathWithin -Candidate $ReportPath -Root $repositoryRoot -Label 'ReportPath'
$git = Get-Command git -ErrorAction SilentlyContinue
if ($null -eq $git) {
  throw 'Git is required for the release security scan.'
}

$tracked = @(& git -c core.safecrlf=false -C $repositoryRoot ls-files 2>$null)
if ($LASTEXITCODE -ne 0) {
  throw 'Unable to enumerate tracked repository files.'
}

$untracked = @(& git -c core.safecrlf=false -C $repositoryRoot ls-files --others --exclude-standard 2>$null)
if ($LASTEXITCODE -ne 0) {
  throw 'Unable to enumerate non-ignored repository files.'
}

$candidateFiles = @($tracked + $untracked | Sort-Object -Unique)
$filesToScan = New-Object System.Collections.Generic.List[string]
$excludedCount = 0
$trackedHapFiles = @($tracked | Where-Object { $_ -match '(?i)\.hap$' })

foreach ($relativePath in $candidateFiles) {
  if ([string]::IsNullOrWhiteSpace($relativePath) -or (Test-ExcludedPath -RelativePath $relativePath)) {
    $excludedCount++
    continue
  }

  $fullPath = Assert-PathWithin -Candidate (Join-Path $repositoryRoot $relativePath) -Root $repositoryRoot -Label 'Repository file'
  if (Test-Path -LiteralPath $fullPath -PathType Leaf) {
    $filesToScan.Add($fullPath)
  }
}

$patterns = @(
  [pscustomobject]@{
    Category = 'Private-key block'
    SourcePattern = '-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----'
    # Match an actual PEM header rather than this scanner's own detection
    # expression (which used to create a perpetual false history finding).
    HistoryPattern = '-----BEGIN[[:space:]][A-Z0-9[:space:]]*PRIVATE KEY-----'
  },
  [pscustomobject]@{
    Category = 'OpenAI-style token'
    SourcePattern = '(?i)\bsk-[A-Za-z0-9_-]{20,}\b'
    HistoryPattern = 'sk-[A-Za-z0-9_-]{20,}'
  },
  [pscustomobject]@{
    Category = 'Bearer authorization value'
    SourcePattern = '(?i)\bauthorization\b\s*[:=]\s*["'']?\s*bearer\s+[A-Za-z0-9._~-]{12,}'
    HistoryPattern = 'Authorization[[:space:]]*[:=].*Bearer[[:space:]]+[A-Za-z0-9._~-]{12,}'
  },
  [pscustomobject]@{
    Category = 'Credential-like assignment'
    SourcePattern = '(?i)\b(api[_-]?key|access[_-]?token|client[_-]?secret|password|passwd)\b\s*[:=]\s*["''][^"''\r\n]{8,}["'']'
    HistoryPattern = '(api[_-]?key|access[_-]?token|client[_-]?secret|password|passwd)[[:space:]]*[:=][[:space:]]*["''][^"'']{8,}["'']'
  }
)

$sourceCounts = @{}
$sourceFileCounts = @{}
$diffCounts = @{}
$historyCounts = @{}
foreach ($pattern in $patterns) {
  $sourceCounts[$pattern.Category] = 0
  $sourceFileCounts[$pattern.Category] = 0
  $diffCounts[$pattern.Category] = 0
  $historyCounts[$pattern.Category] = 0
}

$readFailures = 0
foreach ($file in $filesToScan) {
  if (Test-BinaryExtension -Extension ([System.IO.Path]::GetExtension($file))) {
    continue
  }

  try {
    $content = [System.IO.File]::ReadAllText($file)
  } catch {
    $readFailures++
    continue
  }

  foreach ($pattern in $patterns) {
    $matches = [regex]::Matches($content, $pattern.SourcePattern)
    if ($matches.Count -gt 0) {
      $sourceCounts[$pattern.Category] += $matches.Count
      $sourceFileCounts[$pattern.Category]++
    }
  }
}

$diffScanFailures = 0
$diffText = @()
foreach ($diffArguments in @(@('diff', '--no-ext-diff', '--unified=0', '--'), @('diff', '--cached', '--no-ext-diff', '--unified=0', '--'))) {
  $diffOutput = @(& git -c core.safecrlf=false -C $repositoryRoot @diffArguments 2>$null)
  if ($LASTEXITCODE -gt 1) {
    $diffScanFailures++
  } else {
    $diffText += $diffOutput
  }
}

$combinedDiff = [string]::Join([Environment]::NewLine, [string[]]$diffText)
foreach ($pattern in $patterns) {
  $diffCounts[$pattern.Category] = [regex]::Matches($combinedDiff, $pattern.SourcePattern).Count
}

$historyScanFailures = 0
$historyScanned = $false
$historyHapFiles = @()
$commits = @(& git -c core.safecrlf=false -C $repositoryRoot rev-list --all 2>$null)
if ($LASTEXITCODE -ne 0) {
  $historyScanFailures++
} elseif ($commits.Count -gt 0) {
  $historyScanned = $true
  foreach ($commit in $commits) {
    foreach ($pattern in $patterns) {
      & git -c core.safecrlf=false -C $repositoryRoot grep --quiet -I -E -e $pattern.HistoryPattern $commit -- 2>$null
      if ($LASTEXITCODE -eq 0) {
        $historyCounts[$pattern.Category]++
      } elseif ($LASTEXITCODE -ne 1) {
        $historyScanFailures++
      }
    }
  }

  $historyHapFiles = @(& git -c core.safecrlf=false -C $repositoryRoot log --all --format= --name-only -- '*.hap' 2>$null | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
  if ($LASTEXITCODE -ne 0) {
    $historyScanFailures++
  }
}

$totalFindings = $trackedHapFiles.Count + $historyHapFiles.Count
foreach ($pattern in $patterns) {
  $totalFindings += $sourceCounts[$pattern.Category] + $diffCounts[$pattern.Category] + $historyCounts[$pattern.Category]
}

$scanFailures = $readFailures + $diffScanFailures + $historyScanFailures
$status = if ($scanFailures -gt 0) { 'FAILURE' } elseif ($totalFindings -gt 0) { 'FAILED' } else { 'PASSED' }
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('# Tangbao sanitized release security scan')
$lines.Add('')
$lines.Add(('Date: {0}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss K')))
$lines.Add(('Status: {0}' -f $status))
$lines.Add(('Source files inspected: {0}' -f $filesToScan.Count))
$lines.Add(('Excluded build/log/local-config/connection-profile paths: {0}' -f $excludedCount))
$lines.Add('')
$lines.Add('## Sanitized results')
$lines.Add(('- HAP artifacts in tracked source: {0} files.' -f $trackedHapFiles.Count))
$lines.Add(('- HAP artifact paths in Git history: {0} files.' -f $historyHapFiles.Count))
foreach ($pattern in $patterns) {
  $category = $pattern.Category
  $lines.Add(('- {0}: source {1} matches in {2} files; working-tree {3} matches; history {4} matching commits.' -f $category, $sourceCounts[$category], $sourceFileCounts[$category], $diffCounts[$category], $historyCounts[$category]))
}
$lines.Add(('- Source-read failures: {0}' -f $readFailures))
$lines.Add(('- Working-tree scan failures: {0}' -f $diffScanFailures))
if ($historyScanned) {
  $lines.Add(('- Git history scan failures: {0}' -f $historyScanFailures))
} elseif ($historyScanFailures -gt 0) {
  $lines.Add(('- Git history status: failure ({0} failures).' -f $historyScanFailures))
} else {
  $lines.Add('- Git history status: no commits to scan.')
}
$lines.Add('')
$lines.Add('The scanner intentionally emits no matched content, credential values, header values, or diff text.')

foreach ($line in $lines) {
  Write-Output $line
}

if (-not $DryRun) {
  $reportDirectory = Split-Path -Parent $reportPath
  New-Item -ItemType Directory -Path $reportDirectory -Force | Out-Null
  [System.IO.File]::WriteAllLines($reportPath, [string[]]$lines, [System.Text.Encoding]::UTF8)
}

if ($scanFailures -gt 0) {
  exit 2
}

if ($totalFindings -gt 0) {
  exit 1
}
