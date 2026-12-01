# The only OS-specific file. Branch on $IsWindows/$IsMacOS here and nowhere else.

function Get-DefaultCodeMount {
    # Where themes and plugins live. Docker Desktop (Windows, macOS) reads a shared host folder about 20 ms per file,
    # which made a real site with 20 plugins take 15 s per page (0.9 s from a Docker volume), so volumes are the default
    # there. Native Linux bind mounts are fast, and keeping the folder editable from the host is worth more.
    if ($IsLinux) { 'bind' } else { 'volume' }
}

function Get-DefaultSitesRoot {
    Join-Path ([Environment]::GetFolderPath('UserProfile')) 'Sites'
}

function Get-PortHolder {
    # Returns the owning process name, or $null when the port is free.
    param(
        [Parameter(Mandatory)][int]$Port,
        [ValidateSet('tcp', 'udp')][string]$Protocol = 'tcp'
    )
    if ($IsWindows) {
        $procId = if ($Protocol -eq 'tcp') {
            (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1).OwningProcess
        } else {
            (Get-NetUDPEndpoint -LocalPort $Port -ErrorAction SilentlyContinue | Select-Object -First 1).OwningProcess
        }
        if (-not $procId) { return $null }
        return (Get-Process -Id $procId -ErrorAction SilentlyContinue).ProcessName
    }
    $spec = if ($Protocol -eq 'tcp') { @("-iTCP:$Port", '-sTCP:LISTEN') } else { @("-iUDP:$Port") }
    $line = (& lsof -nP -F c @spec 2>$null) | Where-Object { $_ -like 'c*' } | Select-Object -First 1
    if ($line) { $line.Substring(1) } else { $null }
}

function Get-DockerSocketPath {
    if ($IsWindows) { '//var/run/docker.sock' } else { '/var/run/docker.sock' }
}

function Get-KnownServers {
    # Recognized local servers that may hold ports 80/443. Process = holder process names.
    if ($IsWindows) {
        @(
            [pscustomobject]@{ Name = 'Apache (Laragon, XAMPP, WAMP)'; Process = @('httpd'); Kind = 'process'; Service = $null }
            [pscustomobject]@{ Name = 'nginx'; Process = @('nginx'); Kind = 'process'; Service = $null }
            [pscustomobject]@{ Name = 'IIS'; Process = @('System', 'w3wp'); Kind = 'service'; Service = 'W3SVC' }
        )
    } else {
        @(
            [pscustomobject]@{ Name = 'Apache'; Process = @('httpd', 'apache2'); Kind = 'service'; Service = 'apachectl' }
            [pscustomobject]@{ Name = 'nginx'; Process = @('nginx'); Kind = 'service'; Service = 'nginx' }
        )
    }
}

function Get-PortHolderPid {
    param([Parameter(Mandatory)][int]$Port, [ValidateSet('tcp', 'udp')][string]$Protocol = 'tcp')
    if ($IsWindows) {
        $c = if ($Protocol -eq 'tcp') { Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue }
             else { Get-NetUDPEndpoint -LocalPort $Port -ErrorAction SilentlyContinue }
        return ($c | Select-Object -First 1).OwningProcess
    }
    $spec = if ($Protocol -eq 'tcp') { @("-iTCP:$Port", '-sTCP:LISTEN') } else { @("-iUDP:$Port") }
    $line = (& lsof -nP -F p @spec 2>$null) | Where-Object { $_ -like 'p*' } | Select-Object -First 1
    if ($line) { [int]$line.Substring(1) } else { $null }
}

function Stop-VerifiedProcesses {
    # Stops recorded processes only if each still matches its recorded start time and executable (guards PID reuse).
    # Verifies ALL first and throws before stopping anything on a mismatch; a process already gone is fine.
    param([Parameter(Mandatory)][object[]]$Records)
    $live = @()
    foreach ($r in $Records) {
        $p = Get-Process -Id $r.Pid -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        # StartTime is UTC ticks (int64): immune to ConvertFrom-Json datetime coercion and time zones.
        $delta = [math]::Abs($p.StartTime.ToUniversalTime().Ticks - [int64]$r.StartTime)
        $same = ($p.Path -eq $r.Path) -and ($delta -lt 2 * [TimeSpan]::TicksPerSecond)
        if (-not $same) { throw "Process $($r.Pid) is no longer the process wpd recorded (PID reused). Nothing was stopped; stop the server manually." }
        $live += $r
    }
    foreach ($r in $live) { Stop-Process -Id $r.Pid -Force -ErrorAction SilentlyContinue }
}

function New-WindowsRestartCommand {
    # Builds a Start-Process command from a process's path and full command line (quote-safe for paths with spaces/apostrophes).
    param([Parameter(Mandatory)][string]$ExecutablePath, [string]$CommandLine)
    $q = { param($t) $t -replace "'", "''" }
    $exe = & $q $ExecutablePath
    $wd = & $q (Split-Path $ExecutablePath)
    $procArgs = if ($CommandLine) { $CommandLine -replace '^\s*("[^"]*"|\S+)\s*', '' } else { '' }
    if ($procArgs) { "Start-Process -FilePath '$exe' -ArgumentList '$(& $q $procArgs)' -WorkingDirectory '$wd' -WindowStyle Hidden" }
    else { "Start-Process -FilePath '$exe' -WorkingDirectory '$wd' -WindowStyle Hidden" }
}

function Get-ServerStopPlan {
    # Returns @{Name; Kind; Stop; Start} (PowerShell command strings) or $null if the holder is not recognized.
    param([Parameter(Mandatory)][string]$Holder, [int]$Port)
    $s = Get-KnownServers | Where-Object { $_.Process -contains $Holder } | Select-Object -First 1
    if (-not $s) { return $null }
    if ($IsWindows) {
        if ($s.Kind -eq 'service') {
            $svc = Get-Service -Name $s.Service -ErrorAction SilentlyContinue
            if (-not $svc -or $svc.Status -ne 'Running') { return $null }
            return [pscustomobject]@{ Name = $s.Name; Kind = 'service'
                Stop = "Stop-Service -Name '$($s.Service)' -Force"; Start = "Start-Service -Name '$($s.Service)'" }
        }
        # Without the PID that actually holds the port the plan would be ambiguous: offer nothing.
        if (-not $Port) { return $null }
        $holderPid = Get-PortHolderPid -Port $Port -Protocol tcp
        if (-not $holderPid) { return $null }
        $procs = @(Get-CimInstance Win32_Process -Filter "Name='$Holder.exe'" -ErrorAction SilentlyContinue)
        $hp = $procs | Where-Object { $_.ProcessId -eq $holderPid } | Select-Object -First 1
        if (-not $hp -or -not $hp.ExecutablePath) { return $null }
        # Only the process tree holding the port (connected via parent/child links among same-name processes).
        # Unrelated same-name instances are left alone.
        $tree = [System.Collections.Generic.HashSet[int]]::new(); [void]$tree.Add([int]$hp.ProcessId)
        do {
            $before = $tree.Count
            foreach ($p in $procs) {
                $parentIn = $tree.Contains([int]$p.ParentProcessId)
                $childIn = @($procs | Where-Object { $tree.Contains([int]$_.ProcessId) -and [int]$_.ParentProcessId -eq [int]$p.ProcessId }).Count -gt 0
                if ($parentIn -or $childIn) { [void]$tree.Add([int]$p.ProcessId) }
            }
        } while ($tree.Count -ne $before)
        $members = @($procs | Where-Object { $tree.Contains([int]$_.ProcessId) })
        # Every member must be the same executable with a known start time, or the plan is ambiguous.
        if (@($members | Where-Object { $_.ExecutablePath -ne $hp.ExecutablePath -or -not $_.CreationDate }).Count) { return $null }
        $root = $members | Where-Object { -not $tree.Contains([int]$_.ParentProcessId) } | Select-Object -First 1
        if (-not $root) { return $null }
        $recs = @($members | ForEach-Object {
            [pscustomobject]@{ Pid = [int]$_.ProcessId; StartTime = [int64]$_.CreationDate.ToUniversalTime().Ticks; Path = $_.ExecutablePath } })
        $json = (ConvertTo-Json -InputObject $recs -Compress) -replace "'", "''"
        return [pscustomobject]@{ Name = $s.Name; Kind = 'process'
            Stop = "Stop-VerifiedProcesses -Records (ConvertFrom-Json '$json')"
            Start = New-WindowsRestartCommand -ExecutablePath $root.ExecutablePath -CommandLine $root.CommandLine }
    }
    if ($s.Service -eq 'apachectl') {
        return [pscustomobject]@{ Name = $s.Name; Kind = 'service'; Stop = 'sudo apachectl stop'; Start = 'sudo apachectl start' }
    }
    [pscustomobject]@{ Name = $s.Name; Kind = 'service'
        Stop = "brew services stop $($s.Service)"; Start = "brew services start $($s.Service)" }
}

function Get-MkcertPath {
    $c = Get-Command mkcert -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    $cands = if ($IsWindows) { @(Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\mkcert.exe') }
             else { @('/opt/homebrew/bin/mkcert', '/usr/local/bin/mkcert') }
    $cands | Where-Object { Test-Path $_ } | Select-Object -First 1
}

function New-MkcertCertificate {
    # One certificate whose SANs are exactly $Hosts (never a *.test wildcard: Windows rejects it). The CA must already be trusted.
    param(
        [Parameter(Mandatory)][string[]]$Hosts,
        [Parameter(Mandatory)][string]$CertFile,
        [Parameter(Mandatory)][string]$KeyFile
    )
    $mk = Get-MkcertPath
    if (-not $mk) { throw "mkcert is not installed. Run 'wpd setup'." }
    $out = & $mk -cert-file $CertFile -key-file $KeyFile @Hosts 2>&1
    if ($LASTEXITCODE -ne 0) { throw "mkcert failed (exit $LASTEXITCODE): $($out -join ' ')" }
}

function Install-Mkcert {
    if ($IsWindows) {
        & winget install --id FiloSottile.mkcert -e --accept-source-agreements --accept-package-agreements
    } else {
        & brew install mkcert
    }
    if (-not (Get-MkcertPath)) { throw 'mkcert install did not produce a usable mkcert. Install it manually and re-run wpd setup.' }
}

function Test-MkcertTrusted {
    $mk = Get-MkcertPath
    if (-not $mk) { return $false }
    $pem = Join-Path ((& $mk -CAROOT) | Select-Object -First 1) 'rootCA.pem'
    if (-not (Test-Path $pem)) { return $false }
    if ($IsWindows) {
        $thumb = ([Security.Cryptography.X509Certificates.X509Certificate2]::new($pem)).Thumbprint
        return [bool](Test-Path "Cert:\CurrentUser\Root\$thumb")
    }
    & security verify-cert -c $pem *> $null
    $LASTEXITCODE -eq 0
}

function Test-TestDns {
    # True when the OS routes *.test to the local DNS container.
    if ($IsWindows) {
        return [bool](Get-DnsClientNrptRule -ErrorAction SilentlyContinue | Where-Object { $_.Namespace -contains '.test' -and $_.NameServers -contains '127.0.0.1' })
    }
    (Test-Path /etc/resolver/test) -and ((Get-Content /etc/resolver/test -Raw) -match 'nameserver\s+127\.0\.0\.1')
}

function Register-TestDns {
    # Idempotent: does nothing when the hook already exists. Otherwise elevates once.
    if (Test-TestDns) { return }
    if ($IsWindows) {
        Write-Host 'Registering the .test DNS rule needs administrator rights once (Windows NRPT rule). A UAC prompt will appear.'
        $cmd = "Add-DnsClientNrptRule -Namespace '.test' -NameServers 127.0.0.1"
        Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -ArgumentList '-NoProfile', '-Command', $cmd
    } else {
        Write-Host 'Registering .test DNS needs sudo once (writes /etc/resolver/test).'
        & sudo mkdir -p /etc/resolver
        'nameserver 127.0.0.1' | & sudo tee /etc/resolver/test | Out-Null
    }
    if (-not (Test-TestDns)) { throw 'The .test DNS hook was not created. Re-run wpd setup and approve the elevation prompt.' }
}

function Test-HostsFallback {
    # The Windows NRPT rule can only send .test queries to port 53. With WPD_DNS_PORT moved off 53 (Internet Connection
    # Sharing holds it), the DNS container is unreachable for names, so each site needs a hosts line instead.
    # macOS /etc/resolver accepts a port, so it never needs this.
    $IsWindows -and (Get-WpdConfig).DnsPort -ne 53
}

function Get-HostsPath {
    if ($env:WPD_HOSTS_FILE) { return $env:WPD_HOSTS_FILE }   # tests
    Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
}

function Invoke-WpdElevated {
    # Runs a PowerShell script with administrator rights: directly when this process already has them (or a test hosts
    # file is in use), otherwise through one UAC prompt. -EncodedCommand avoids any quoting of the script.
    param([Parameter(Mandatory)][string]$Script)
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($admin -or $env:WPD_HOSTS_FILE) { & ([scriptblock]::Create($Script)); return }
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script))
    Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -Wait -ArgumentList '-NoProfile', '-EncodedCommand', $enc
}

function Test-SiteHosts {
    # True when the hosts file already maps <name>.test (wpd's line or one the user added by hand).
    param([Parameter(Mandatory)][string]$Name)
    $h = Get-HostsPath
    if (-not (Test-Path -LiteralPath $h)) { return $false }
    $tld = (Get-WpdConfig).Tld
    [bool](Get-Content -LiteralPath $h | Where-Object { $_ -notmatch '^\s*#' -and $_ -match "(^|\s)$([regex]::Escape("$Name.$tld"))(\s|#|$)" })
}

function Add-SiteHosts {
    # Never throws: the site works once the line exists, so a declined prompt only costs a warning with the manual fix.
    param([Parameter(Mandatory)][string]$Name)
    Assert-SiteName $Name
    if (-not (Test-HostsFallback) -or (Test-SiteHosts $Name)) { return }
    $tld = (Get-WpdConfig).Tld
    $line = "127.0.0.1 $Name.$tld mail.$Name.$tld # wpd:$Name"
    $h = Get-HostsPath
    Write-Host "Adding '$Name.$tld' to the hosts file (DNS runs on port $((Get-WpdConfig).DnsPort), which the .test rule cannot reach). A UAC prompt may appear."
    # Name is validated ([a-z0-9-]), so it is safe inside single quotes.
    $script = "`$h = '$($h.Replace("'", "''"))'; `$t = if (Test-Path -LiteralPath `$h) { [IO.File]::ReadAllText(`$h) } else { '' }; " +
        "`$pre = if (`$t -and -not `$t.EndsWith([char]10)) { [Environment]::NewLine } else { '' }; " +
        "[IO.File]::AppendAllText(`$h, `$pre + '$line' + [Environment]::NewLine); if (-not `$env:WPD_HOSTS_FILE) { ipconfig /flushdns | Out-Null }"
    try { Invoke-WpdElevated $script } catch { }
    if (-not (Test-SiteHosts $Name)) { Write-Warning "The hosts line was not added. Add this line to $h as administrator: $line" }
}

function Remove-SiteHosts {
    # Removes only lines wpd added (marker '# wpd:<name>'); a hand-written line is left alone and mentioned.
    param([Parameter(Mandatory)][string]$Name)
    Assert-SiteName $Name
    $h = Get-HostsPath
    if (-not $IsWindows -or -not (Test-Path -LiteralPath $h)) { return }
    $marker = "# wpd:$Name"
    $ours = @(Get-Content -LiteralPath $h | Where-Object { $_.TrimEnd().EndsWith($marker) })
    if ($ours) {
        Write-Host "Removing '$Name' from the hosts file. A UAC prompt may appear."
        $script = "`$h = '$($h.Replace("'", "''"))'; `$keep = @([IO.File]::ReadAllLines(`$h) | Where-Object { -not `$_.TrimEnd().EndsWith('$marker') }); " +
            "[IO.File]::WriteAllText(`$h, ((`$keep -join [Environment]::NewLine) + [Environment]::NewLine)); if (-not `$env:WPD_HOSTS_FILE) { ipconfig /flushdns | Out-Null }"
        try { Invoke-WpdElevated $script } catch { }
        if (@(Get-Content -LiteralPath $h | Where-Object { $_.TrimEnd().EndsWith($marker) })) { Write-Warning "Could not remove the '$Name' line from $h; delete it by hand as administrator." }
    }
    if (Test-SiteHosts $Name) { Write-Warning "$h still maps $Name.$((Get-WpdConfig).Tld) (a line wpd did not add); remove it by hand if you no longer need it." }
}

function Get-TarPath {
    # Windows: the built-in bsdtar. A GNU tar earlier on PATH (Git for Windows) reads "C:\x" as a remote host.
    if ($IsWindows) {
        $t = Join-Path $env:SystemRoot 'System32\tar.exe'
        if (Test-Path -LiteralPath $t) { return $t }
    }
    'tar'
}

function Invoke-WpdProcess {
    # Runs an external program without a shell (each argument is passed as-is, nothing is re-parsed) and without the
    # PowerShell pipeline, which would re-encode binary output. With -OutFile, stdout streams to that file byte for byte.
    # Stdin is closed immediately so the program can never wait on (or read) the caller's input.
    # Returns @{ ExitCode; Stdout (empty when -OutFile is used); Stderr }.
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$OutFile,
        [string]$WorkingDirectory
    )
    $exe = Get-Command $FilePath -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $exe) { throw "'$FilePath' was not found on this computer. Install it (Windows: Settings > Optional features > OpenSSH Client; macOS has it built in)." }
    $psi = [Diagnostics.ProcessStartInfo]::new($exe.Source)
    foreach ($a in $ArgumentList) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
    $p = [Diagnostics.Process]::new()
    $p.StartInfo = $psi
    [void]$p.Start()
    try {
        $p.StandardInput.Close()
        $errTask = $p.StandardError.ReadToEndAsync()
        $stdout = ''
        if ($OutFile) {
            $fs = [IO.File]::Create($OutFile)
            try { $p.StandardOutput.BaseStream.CopyTo($fs) } finally { $fs.Dispose() }
        } else { $stdout = $p.StandardOutput.ReadToEnd() }
        $p.WaitForExit()
        [pscustomobject]@{ ExitCode = $p.ExitCode; Stdout = $stdout; Stderr = $errTask.GetAwaiter().GetResult() }
    } finally {
        if (-not $p.HasExited) { try { $p.Kill($true) } catch { } }
        $p.Dispose()
    }
}
