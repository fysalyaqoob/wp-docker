#!/usr/bin/env pwsh
#requires -Version 7.3
param([Parameter(Position = 0)][string]$Command = 'help', [Parameter(ValueFromRemainingArguments)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
foreach ($f in 'Platform', 'Config', 'Docker', 'Infra', 'Doctor', 'Site', 'Safety', 'CloneSsh', 'Wpress') { . (Join-Path $PSScriptRoot "lib/$f.ps1") }

$usage = @'
Usage: wpd <command> [args]
  setup | doctor | resume | new | clone | up | down | list | wp | rm | help
  new <name> [--php 8.3] [--bind-code]
                           create a WordPress site at https://<name>.test
  up|down <name>           start / stop a site (data is kept)
  list                     show sites and whether they run
  wp <name> <args>         run WP-CLI in a site, for example: wpd wp acme plugin list
  rm <name> [--force]      delete a site (asks first unless --force)
  clone <name> --ssh <user@host|alias> --path </remote/wordpress/folder> [--php 8.3] [--no-uploads] [--bind-code]
                           clone a live site over SSH (key or agent login, remote WP-CLI needed)
  clone <name> --wpress <file> [--old-url https://live.example.com] [--php 8.3] [--no-uploads] [--bind-code]
                           clone from an All-in-One WP Migration .wpress file (no plugin or license needed)
  --php                    default 8.3; a .wpress clone uses the live site's version
  --bind-code              keep themes and plugins in the site folder so you can edit them from the host. By default on
                           Windows and macOS they live in a Docker volume, which is much faster (see WPD_CODE_MOUNT)
  clone: live URL replacement is a plain text replace, so https://live.com also rewrites inside https://live.com.au
'@

function Read-SiteArgs {
    # Returns @{ Name; Php; Force; CodeMount } from "<name> [--php 8.3] [--force] [--bind-code]".
    param([string[]]$Tokens)
    $r = @{ Name = $null; Php = $null; Force = $false; CodeMount = $null }
    $Tokens = @($Tokens | Where-Object { $_ })
    for ($i = 0; $i -lt $Tokens.Count; $i++) {
        switch -Regex ($Tokens[$i]) {
            '^--?php$' { $i++; if ($i -ge $Tokens.Count) { throw '--php needs a version, for example --php 8.3.' }; $r.Php = $Tokens[$i]; break }
            '^--?force$' { $r.Force = $true; break }
            '^--?bind-code$' { $r.CodeMount = 'bind'; break }
            '^-' { throw "Unknown option '$($Tokens[$i])'." }
            default { if ($r.Name) { throw "Unexpected argument '$($Tokens[$i])'." }; $r.Name = $Tokens[$i] }
        }
    }
    $r
}

function Read-CloneArgs {
    # Returns @{ Name; Ssh; Path; Wpress; OldUrl; Php; NoUploads; CodeMount } from "<name> --ssh <target> --path <dir> [--php 8.3] [--no-uploads] [--bind-code] | --wpress <file>".
    param([string[]]$Tokens)
    $r = @{ Name = $null; Ssh = $null; Path = $null; Wpress = $null; OldUrl = $null; Php = $null; NoUploads = $false; CodeMount = $null }
    $Tokens = @($Tokens | Where-Object { $_ })
    for ($i = 0; $i -lt $Tokens.Count; $i++) {
        $t = $Tokens[$i]
        if ($t -match '^--?(ssh|path|wpress|old-url|php)$') {
            $i++
            if ($i -ge $Tokens.Count) {
                if ($Matches[1] -eq 'php') { throw '--php needs a version, for example --php 8.3.' }
                throw "$t needs a value."
            }
            $key = if ($Matches[1] -eq 'old-url') { 'OldUrl' } else { (Get-Culture).TextInfo.ToTitleCase($Matches[1]) }
            $r[$key] = $Tokens[$i]
        }
        elseif ($t -match '^--?no-uploads$') { $r.NoUploads = $true }
        elseif ($t -match '^--?bind-code$') { $r.CodeMount = 'bind' }
        elseif ($t.StartsWith('-')) { throw "Unknown option '$t'." }
        elseif ($r.Name) { throw "Unexpected argument '$t'." }
        else { $r.Name = $t }
    }
    $r
}

function Get-RequiredName {
    param($Parsed, [string]$Verb)
    if (-not $Parsed.Name) { throw "Usage: wpd $Verb <name>" }
    $Parsed.Name
}

switch ($Command) {
    'setup' { Initialize-Infra }
    'resume' { Resume-PortConflicts }
    'doctor' { if (@(Invoke-Doctor | Where-Object { -not $_.Ok }).Count) { exit 1 } }
    'new' {
        $p = Read-SiteArgs $Rest
        $php = if ($p.Php) { $p.Php } else { '8.3' }
        $s = New-WpdSite (Get-RequiredName $p 'new') -Php $php -CodeMount $p.CodeMount
        Write-Host ''
        Write-Host "Site ready: $($s.Url)"
        Write-Host "Admin login: $($s.AdminUser) / $($s.AdminPassword)"
        Write-Host "Folder: $($s.Path) (credentials in .wpd-credentials.txt)"
    }
    'up' { Start-WpdSite (Get-RequiredName (Read-SiteArgs $Rest) 'up') }
    'down' { Stop-WpdSite (Get-RequiredName (Read-SiteArgs $Rest) 'down') }
    'list' {
        Assert-DockerRunning
        $sites = @(Get-WpdSites)
        if (-not $sites) { Write-Host "No sites yet. Create one with 'wpd new <name>'." }
        else { $sites | Format-Table Name, Url, Running -AutoSize | Out-String | Write-Host }
    }
    'wp' {
        $name, $wpArgs = $Rest
        if (-not $name -or -not $wpArgs) { throw 'Usage: wpd wp <name> <wp-cli arguments>, for example: wpd wp acme plugin list' }
        Invoke-SiteWpCliPassthrough $name $wpArgs
        exit $LASTEXITCODE
    }
    'rm' {
        $p = Read-SiteArgs $Rest
        Remove-WpdSite (Get-RequiredName $p 'rm') -Force:$p.Force
    }
    'clone' {
        $p = Read-CloneArgs $Rest
        if ($p.Wpress -and $p.Ssh) { throw 'Use either --ssh or --wpress, not both.' }
        if ($p.Wpress) {
            if (-not $p.Name) { throw 'Usage: wpd clone <name> --wpress <file> [--old-url https://live.example.com] [--php 8.3] [--no-uploads] [--bind-code]' }
            $s = Import-Wpress -Name $p.Name -File $p.Wpress -OldUrl $p.OldUrl -Php $p.Php -NoUploads:$p.NoUploads -CodeMount $p.CodeMount
        } else {
            if (-not $p.Name -or -not $p.Ssh -or -not $p.Path) { throw 'Usage: wpd clone <name> --ssh <user@host> --path </remote/wordpress/folder> [--php 8.3] [--no-uploads] [--bind-code]' }
            $s = Import-LiveSite -Name $p.Name -Target $p.Ssh -RemotePath $p.Path -Php $p.Php -NoUploads:$p.NoUploads -CodeMount $p.CodeMount
        }
        Write-Host ''
        Write-Host "Clone ready: $($s.Url)"
        Write-Host "Admin login: $($s.AdminUser) / $($s.AdminPassword)"
        Write-Host "Folder: $($s.Path) (credentials in .wpd-credentials.txt)"
    }
    'help' { Write-Host $usage }
    default { Write-Host "Unknown command '$Command'."; Write-Host $usage; exit 1 }
}
