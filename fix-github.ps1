param(
  [string]$Ip = '',      # explicit address; empty means probe and choose
  [switch]$Force,        # re-pin even when the current address still works
  [switch]$DryRun        # probe and report only, never touch hosts
)
$ErrorActionPreference = 'Stop'

# Everything lives next to this script, so the folder can be cloned anywhere.
$root     = $PSScriptRoot
$hosts    = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$log      = Join-Path $root 'fix-github.log'
$probeJs  = Join-Path $root 'github-probe.js'
$blockTag = 'DSH-GITHUB-FIX'

# github.com edge addresses. Selection is by real TLS+HTTP success, never by
# raw TCP latency: several edges accept the TCP handshake and then stall, and
# picking by connect time keeps selecting exactly those.
$candidates = @(
  '20.205.243.166', '140.82.121.3', '140.82.113.3', '140.82.112.3',
  '20.27.177.113', '20.207.73.82', '20.248.137.48', '4.208.26.197',
  '20.26.156.215', '140.82.114.4', '140.82.116.4', '20.200.245.247'
)

function Log([string]$text) { $text | Out-File -FilePath $log -Append -Encoding utf8 }
function Say([string]$text) { Write-Host $text }

function Find-Node {
  $tries = @()
  $onPath = Get-Command node -ErrorAction SilentlyContinue
  if ($onPath) { $tries += $onPath.Source }
  $tries += (Join-Path $env:USERPROFILE '.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\node\bin\node.exe')
  $tries += (Join-Path $env:ProgramFiles 'nodejs\node.exe')
  $tries += (Join-Path ${env:ProgramFiles(x86)} 'nodejs\node.exe')
  foreach ($candidate in $tries) {
    if ($candidate -and (Test-Path $candidate)) { return $candidate }
  }
  return $null
}

function Get-PinnedIp {
  if (-not (Test-Path $hosts)) { return '' }
  $inBlock = $false
  foreach ($line in (Get-Content -Path $hosts)) {
    if ($line -match '^# >>> DSH-GITHUB-FIX >>>') { $inBlock = $true; continue }
    if ($line -match '^# <<< DSH-GITHUB-FIX <<<') { $inBlock = $false; continue }
    if ($inBlock -and $line -match '^\s*([0-9.]+)\s+github\.com\s*$') { return $Matches[1] }
  }
  return ''
}

# Probe returns a hashtable: ip -> @{ ok = [bool]; ms = [int]; status = '200' }
function Probe([string[]]$addresses) {
  $result = @{}
  if (-not $script:nodePath) { throw 'node.exe not found; cannot probe' }
  $output = & $script:nodePath $probeJs @addresses 2>&1
  foreach ($line in $output) {
    $parts = ([string]$line).Trim() -split '\s+'
    if ($parts.Count -ge 3) {
      $entry = @{ ok = ($parts[1] -eq 'ok'); ms = 0; status = '' }
      if ($entry.ok) {
        $entry.ms = [int]$parts[2]
        if ($parts.Count -ge 4) { $entry.status = $parts[3] }
      }
      $result[$parts[0]] = $entry
    }
  }
  return $result
}

# What the browser does: system resolver (hosts included) plus the OS TLS stack.
function Test-BrowserStack([string]$url) {
  $watch = [Diagnostics.Stopwatch]::StartNew()
  try {
    $response = Invoke-WebRequest -Uri $url -Method Head -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop
    return @{ ok = $true; status = [int]$response.StatusCode; ms = [int]$watch.ElapsedMilliseconds; error = '' }
  } catch {
    return @{ ok = $false; status = 0; ms = [int]$watch.ElapsedMilliseconds; error = $_.Exception.Message }
  }
}

function Write-Pin([string]$address) {
  $lines = @(Get-Content -Path $hosts)
  $out = New-Object System.Collections.Generic.List[string]
  $inBlock = $false
  foreach ($line in $lines) {
    if ($line -match '^# >>> DSH-GITHUB-FIX >>>') { $inBlock = $true; continue }
    if ($line -match '^# <<< DSH-GITHUB-FIX <<<') { $inBlock = $false; continue }
    if ($inBlock) { continue }
    $out.Add($line)
  }
  if ($address) {
    $out.Add("# >>> $blockTag >>>")
    $out.Add("$address github.com")
    $out.Add("$address www.github.com")
    $out.Add("# <<< $blockTag <<<")
  }
  $text = ($out -join "`r`n") + "`r`n"
  $tmp = Join-Path $env:TEMP 'hosts.new'
  [System.IO.File]::WriteAllText($tmp, $text, [System.Text.Encoding]::ASCII)
  cmd /c "attrib -r -s -h `"$hosts`"" | Out-Null
  cmd /c "copy /y `"$tmp`" `"$hosts`"" | Out-Null
  if ($LASTEXITCODE -ne 0) {
    [System.IO.File]::WriteAllText($hosts, $text, [System.Text.Encoding]::ASCII)
  }
  ipconfig /flushdns | Out-Null
  Start-Sleep -Milliseconds 300
}

if (Test-Path $log) { Remove-Item $log -Force }
Log "=== fix-github $(Get-Date -Format s) ==="

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$script:nodePath = Find-Node
Log "admin: $isAdmin  dry-run: $([bool]$DryRun)  node: $script:nodePath"
if (-not $script:nodePath) { throw 'node.exe not found (looked on PATH, in the DSH runtime and in Program Files)' }
if (-not (Test-Path $probeJs)) { throw "probe script missing: $probeJs" }

$pinned = Get-PinnedIp
Log "pinned now: $(if ($pinned) { $pinned } else { '(none)' })"

# 1. Is the current pin still usable? Nothing to do when it is.
if ($pinned -and -not $Force -and -not $Ip) {
  $current = Probe @($pinned)
  $state = $current[$pinned]
  if ($state -and $state.ok) {
    $browser = Test-BrowserStack 'https://github.com/'
    Log "existing pin answers: $pinned http $($state.status) $($state.ms)ms; browser-stack ok=$($browser.ok) status=$($browser.status) ms=$($browser.ms)"
    if ($browser.ok -or $DryRun) {
      $note = if ($browser.ok) { "http $($browser.status), $($browser.ms) ms" } else { "$($state.ms) ms (probe only)" }
      Say "github.com pin is already healthy: $pinned ($note)"
      Log '--- done ---'
      Get-Content -Path $log | Write-Host
      exit 0
    }
    Log 'probe passes but the OS stack does not; re-pinning'
  } else {
    Log "existing pin is dead: $pinned"
  }
}

# 2. Assemble candidates: DNS answers plus the known edge list.
$addresses = New-Object System.Collections.Generic.List[string]
if ($Ip) { $addresses.Add($Ip) }
foreach ($server in @('223.5.5.5', '119.29.29.29')) {
  try {
    $records = Resolve-DnsName github.com -Type A -Server $server -DnsOnly -ErrorAction Stop |
      Where-Object { $_.IPAddress }
    foreach ($record in $records) { $addresses.Add([string]$record.IPAddress) }
    Log "dns $server -> $((($records | ForEach-Object { $_.IPAddress }) -join ', '))"
  } catch {
    Log "dns $server failed: $($_.Exception.Message)"
  }
}
foreach ($address in $candidates) { $addresses.Add($address) }
$addresses = @($addresses | Select-Object -Unique)

# A degraded link answers one probe and drops the next: retry in rounds and only
# give up when nothing answered across every round.
if (-not $env:GITHUB_PROBE_TIMEOUT) { $env:GITHUB_PROBE_TIMEOUT = '9000' }
$seen = @{}
$round1 = Probe $addresses
foreach ($address in $addresses) {
  $state = $round1[$address]
  if ($state -and $state.ok) {
    $seen[$address] = $state.ms
    Log "probe $address -> http $($state.status) in $($state.ms)ms"
  } else {
    Log "probe $address -> no answer"
  }
}

# Keep only addresses that answer twice; a single hit can be one lucky packet.
$healthy = @()
if ($seen.Count -gt 0) {
  $again = Probe @($seen.Keys)
  foreach ($address in $seen.Keys) {
    $state = $again[$address]
    if ($state -and $state.ok) {
      Log "re-probe $address -> http $($state.status) in $($state.ms)ms (confirmed)"
      $healthy += [pscustomobject]@{ ip = $address; ms = $state.ms; status = $state.status }
    } else {
      Log "re-probe $address -> flapped, kept as a fallback only"
    }
  }
}

# Nothing confirmed twice: use whatever a later full round still answers, because
# during a bad window a single hit is often all the link gives.
if ($healthy.Count -eq 0) {
  Log 'no address answered twice; running one more full round'
  $round3 = Probe $addresses
  foreach ($address in $addresses) {
    $state = $round3[$address]
    if ($state -and $state.ok) {
      Log "round 3 $address -> http $($state.status) in $($state.ms)ms"
      $healthy += [pscustomobject]@{ ip = $address; ms = $state.ms; status = $state.status }
    }
  }
  if ($healthy.Count -gt 0) { Log 'using single-hit addresses: the link is unstable right now' }
}

$healthy = @($healthy | Sort-Object ms)

if ($healthy.Count -gt 0) {
  $best = $healthy[0]
  Log "chosen: $($best.ip) ($($best.ms)ms, http $($best.status))"
} else {
  $best = $null
  Log 'chosen: none - every candidate failed HTTPS in every round'
}

if ($DryRun) {
  Say '--- dry run, hosts untouched ---'
  if ($best) { Say "would pin: $($best.ip) ($($best.ms) ms)" } else { Say 'no usable address right now' }
  Get-Content -Path $log | Write-Host
  exit 0
}
if (-not $isAdmin) { throw 'administrator rights required to rewrite hosts; run the elevated cmd wrapper' }

# 4. Write the pin (or drop it so DNS takes over again).
if (-not $best) {
  # Nothing answered at all. Test what the plain DNS path does before deciding.
  Write-Pin ''
  $dnsTest = Test-BrowserStack 'https://github.com/'
  Log "no candidate answered; DNS path ok=$($dnsTest.ok) status=$($dnsTest.status) ms=$($dnsTest.ms) err=$($dnsTest.error)"
  Log "hosts length: $((Get-Item $hosts -Force).Length)"
  Log '--- github lines ---'
  Select-String -Path $hosts -Pattern 'github' | ForEach-Object { Log $_.Line }
  Log '--- done ---'
  Get-Content -Path $log | Write-Host

  if ($dnsTest.ok) {
    Say ''
    Say 'no pinned address answered, but plain DNS works; the pin stays removed. Reload the browser page.'
    exit 0
  }
  if ($pinned) {
    Write-Pin $pinned
    Say ''
    Say "every candidate failed; kept the previous pin ($pinned). The link looks down end to end - retry in a few minutes."
  } else {
    Say ''
    Say 'every candidate failed and plain DNS fails too; nothing pinned. Retry in a few minutes.'
  }
  exit 2
}

# 4b. Pin, then confirm through the OS stack. Fall through to the next
# confirmed address when the first one turns out to be a flash in the pan.
$verified = $null
foreach ($candidate in @($healthy | Select-Object -First 3)) {
  Write-Pin $candidate.ip
  $main = Test-BrowserStack 'https://github.com/'
  Log "browser-stack github.com via $($candidate.ip) -> ok=$($main.ok) status=$($main.status) ms=$($main.ms) err=$($main.error)"
  if ($main.ok) { $verified = $candidate; break }
  Log "pin $($candidate.ip) failed the browser-stack check; trying the next one"
}

if (-not $verified) {
  # Probes passed but the OS stack never did: keep the fastest probed address
  # rather than dropping the pin on a local TLS quirk.
  $verified = $best
  Log "browser-stack check failed for every candidate; keeping $($best.ip) on probe evidence"
}

Log "hosts length: $((Get-Item $hosts -Force).Length)"
Log '--- github lines ---'
Select-String -Path $hosts -Pattern 'github' | ForEach-Object { Log $_.Line }

# 5. Report the neighbouring hosts the page also needs.
$api = Test-BrowserStack 'https://api.github.com/'
Log "browser-stack api.github.com -> ok=$($api.ok) status=$($api.status) ms=$($api.ms) err=$($api.error)"
$assets = Test-BrowserStack 'https://github.githubassets.com/favicons/favicon.svg'
Log "browser-stack githubassets -> ok=$($assets.ok) status=$($assets.status) ms=$($assets.ms) err=$($assets.error)"

$main = Test-BrowserStack 'https://github.com/'
Log "final browser-stack github.com -> ok=$($main.ok) status=$($main.status) ms=$($main.ms) err=$($main.error)"

Log '--- done ---'
Get-Content -Path $log | Write-Host

if (-not $main.ok) {
  Say ''
  Say "pinned $($verified.ip) but the OS stack still fails. See the log above."
  exit 2
}
Say ''
Say "done: github.com -> $($verified.ip) ($($verified.ms) ms, http $($verified.status)). Reload the browser page."
exit 0
