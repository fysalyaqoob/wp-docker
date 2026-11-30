BeforeAll {
    . "$PSScriptRoot/../lib/Platform.ps1"
    . "$PSScriptRoot/../lib/Config.ps1"
}

Describe 'site hosts lines (Windows, temp hosts file)' -Skip:(-not $IsWindows) {
    BeforeEach {
        $script:saved = @{}
        foreach ($n in 'WPD_HOME', 'WPD_DNS_PORT', 'WPD_HOSTS_FILE') { $script:saved[$n] = [Environment]::GetEnvironmentVariable($n) }
        $env:WPD_HOME = Join-Path ([IO.Path]::GetTempPath()) "wpd-hosts-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        New-Item -ItemType Directory $env:WPD_HOME | Out-Null
        $env:WPD_HOSTS_FILE = Join-Path $env:WPD_HOME 'hosts'
        Set-Content $env:WPD_HOSTS_FILE "# comment mentioning ghost.test`n127.0.0.1 localhost" -NoNewline
        $env:WPD_DNS_PORT = '5354'
    }
    AfterEach {
        Remove-Item $env:WPD_HOME -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($n in $script:saved.Keys) { [Environment]::SetEnvironmentVariable($n, $script:saved[$n]) }
    }

    It 'adds one marked line for the site and its mail host, on its own line, once' {
        Add-SiteHosts 'acme' 6>$null
        Add-SiteHosts 'acme' 6>$null
        $lines = Get-Content $env:WPD_HOSTS_FILE
        $lines | Should -Contain '127.0.0.1 localhost'
        @($lines | Where-Object { $_ -eq '127.0.0.1 acme.test mail.acme.test # wpd:acme' }).Count | Should -Be 1
        Test-SiteHosts 'acme' | Should -BeTrue
    }
    It 'does nothing when DNS runs on port 53' {
        $env:WPD_DNS_PORT = $null
        Add-SiteHosts 'acme' 6>$null
        Test-SiteHosts 'acme' | Should -BeFalse
    }
    It 'respects a hand-written line and ignores comments and lookalike names' {
        Test-SiteHosts 'ghost' | Should -BeFalse
        Add-Content $env:WPD_HOSTS_FILE "`n127.0.0.1 myacme.test acme.tester"
        Test-SiteHosts 'acme' | Should -BeFalse
        Add-Content $env:WPD_HOSTS_FILE '127.0.0.1   acme.test'
        Add-SiteHosts 'acme' 6>$null
        @(Get-Content $env:WPD_HOSTS_FILE | Where-Object { $_ -match 'wpd:acme' }).Count | Should -Be 0
    }
    It 'removes only its own marked lines and warns about a hand-written one' {
        Add-SiteHosts 'acme' 6>$null
        Add-SiteHosts 'other' 6>$null
        Remove-SiteHosts 'acme' 6>$null
        $lines = Get-Content $env:WPD_HOSTS_FILE
        ($lines -join "`n") | Should -Not -Match 'wpd:acme'
        $lines | Should -Contain '127.0.0.1 other.test mail.other.test # wpd:other'
        $lines | Should -Contain '127.0.0.1 localhost'
        Add-Content $env:WPD_HOSTS_FILE '127.0.0.1 other.test'
        Remove-SiteHosts 'other' 6>$null -WarningVariable w -WarningAction SilentlyContinue
        "$w" | Should -Match 'did not add'
    }
    It 'rejects an unsafe name before touching the file' {
        { Add-SiteHosts "x'; rm" } | Should -Throw
        { Remove-SiteHosts '..\x' } | Should -Throw
    }
}
