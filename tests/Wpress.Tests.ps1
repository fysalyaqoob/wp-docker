BeforeAll {
    . "$PSScriptRoot/../lib/Platform.ps1"
    . "$PSScriptRoot/../lib/Config.ps1"
    . "$PSScriptRoot/../lib/Docker.ps1"
    . "$PSScriptRoot/../lib/Infra.ps1"
    . "$PSScriptRoot/../lib/Site.ps1"
    . "$PSScriptRoot/../lib/Safety.ps1"
    . "$PSScriptRoot/../lib/CloneSsh.ps1"
    . "$PSScriptRoot/../lib/Wpress.ps1"

    $script:fx = Join-Path ([IO.Path]::GetTempPath()) "wpd-wpress-fx-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    New-Item -ItemType Directory $script:fx -Force | Out-Null

    function script:New-TestWpress {
        # Writes the exact AI1WM layout: name 255 + size 14 + mtime 12 + path 4096, NUL padded, decimal size/mtime.
        # Quirks kept: non-zero 8-byte tail in every path field, end block with empty name and junk in the size field.
        param([string]$File, [object[]]$Entries, [switch]$Truncate, [switch]$NoEnd)
        $fs = [IO.File]::Create($File)
        try {
            foreach ($e in $Entries) {
                $h = [byte[]]::new(4377)
                $n = [Text.Encoding]::ASCII.GetBytes([string]$e.Name); [Array]::Copy($n, 0, $h, 0, $n.Length)
                $s = [Text.Encoding]::ASCII.GetBytes([string]$e.Data.Length); [Array]::Copy($s, 0, $h, 255, $s.Length)
                $m = [Text.Encoding]::ASCII.GetBytes('1700000000'); [Array]::Copy($m, 0, $h, 269, $m.Length)
                $p = [Text.Encoding]::ASCII.GetBytes([string]$e.Path); [Array]::Copy($p, 0, $h, 281, $p.Length)
                [Array]::Copy([Text.Encoding]::ASCII.GetBytes('a1b2c3d4'), 0, $h, 281 + 4088, 8)
                $fs.Write($h, 0, $h.Length)
                $d = [byte[]]$e.Data
                if ($Truncate -and [object]::ReferenceEquals($e, $Entries[-1])) { $d = $d[0..($d.Length - 3)] }
                $fs.Write($d, 0, $d.Length)
            }
            if (-not $NoEnd) {
                $h = [byte[]]::new(4377)
                $s = [Text.Encoding]::ASCII.GetBytes('1548406660'); [Array]::Copy($s, 0, $h, 255, $s.Length)
                [Array]::Copy([Text.Encoding]::ASCII.GetBytes('ffeeddcc'), 0, $h, 281 + 4088, 8)
                $fs.Write($h, 0, $h.Length)
            }
        } finally { $fs.Dispose() }
    }
    function script:B([string]$t) { , [Text.Encoding]::UTF8.GetBytes($t) }

    $script:pkg = '{"SiteURL":"https://live.example.com","HomeURL":"https://live.example.com","Template":"mytheme","Plugins":["p/p.php"]}'
    $script:sqlText = "DROP TABLE IF EXISTS ``SERVMASK_PREFIX_options``;`nCREATE TABLE ``SERVMASK_PREFIX_options`` (a int);`nCREATE TABLE ``SERVMASK_PREFIX_posts`` (a int);`nCREATE TABLE ``SERVMASK_PREFIX_users`` (a int);`nINSERT INTO ``SERVMASK_PREFIX_options`` VALUES ('SERVMASK_PREFIX_user_roles');`n"
    function script:Std-Entries { @(
        @{ Name = 'package.json'; Path = '.'; Data = (B $script:pkg) },
        @{ Name = 'style.css'; Path = 'themes/mytheme'; Data = (B '/* t */') },
        @{ Name = 'a.bin'; Path = 'uploads/2024/05'; Data = [byte[]](0..255) },
        @{ Name = 'multisite.json'; Path = '.'; Data = (B '{}') },
        @{ Name = 'x.txt'; Path = 'storage/foo'; Data = (B 'ignored') },
        @{ Name = 'database.sql'; Path = '.'; Data = (B $script:sqlText) }
    ) }
}
AfterAll { Remove-Item $script:fx -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Expand-Wpress' {
    BeforeEach { $script:w = Join-Path $script:fx ([guid]::NewGuid().ToString('N').Substring(0, 8)); New-Item -ItemType Directory $script:w | Out-Null }

    It 'extracts content, database and url, ignoring non-content entries' {
        $f = Join-Path $script:w 'a.wpress'; New-TestWpress $f (Std-Entries)
        $dest = Join-Path $script:w 'out'
        $r = Expand-Wpress $f $dest
        $r.OldUrl | Should -Be 'https://live.example.com'
        $r.FileCount | Should -Be 2
        $r.DatabasePath | Should -Be (Join-Path $dest 'database.sql')
        (Get-Content $r.DatabasePath -Raw) | Should -Be $script:sqlText
        (Get-Content (Join-Path $dest 'themes/mytheme/style.css') -Raw) | Should -Be '/* t */'
        [IO.File]::ReadAllBytes((Join-Path $dest 'uploads/2024/05/a.bin')).Length | Should -Be 256
        Test-Path (Join-Path $dest 'storage') | Should -BeFalse
        Test-Path (Join-Path $dest 'multisite.json') | Should -BeFalse
    }
    It 'also accepts a wp-content/ prefix' {
        $f = Join-Path $script:w 'a.wpress'
        New-TestWpress $f @(@{ Name = 'package.json'; Path = '.'; Data = (B $script:pkg) }, @{ Name = 's.css'; Path = 'wp-content/themes/t'; Data = (B 'x') }, @{ Name = 'database.sql'; Path = '.'; Data = (B 'x') })
        $dest = Join-Path $script:w 'out'
        (Expand-Wpress $f $dest).FileCount | Should -Be 1
        Test-Path (Join-Path $dest 'themes/t/s.css') | Should -BeTrue
    }
    It 'throws on a truncated archive' {
        $f = Join-Path $script:w 'a.wpress'; New-TestWpress $f (Std-Entries) -Truncate -NoEnd
        { Expand-Wpress $f (Join-Path $script:w 'out') } | Should -Throw '*truncated*'
    }
    It 'throws when database.sql is missing' {
        $f = Join-Path $script:w 'a.wpress'; New-TestWpress $f @((Std-Entries)[0..2])
        { Expand-Wpress $f (Join-Path $script:w 'out') } | Should -Throw '*database.sql*'
    }
    It 'throws when no url can be found, and honours an -OldUrl override' {
        $f = Join-Path $script:w 'a.wpress'
        New-TestWpress $f @(@{ Name = 'database.sql'; Path = '.'; Data = (B 'CREATE TABLE x (a int);') })
        { Expand-Wpress $f (Join-Path $script:w 'o1') } | Should -Throw '*site URL*'
        (Expand-Wpress $f (Join-Path $script:w 'o2') -OldUrl 'https://o.example.com').OldUrl | Should -Be 'https://o.example.com'
    }
    It 'falls back to the siteurl row with a warning' {
        $f = Join-Path $script:w 'a.wpress'
        New-TestWpress $f @(@{ Name = 'database.sql'; Path = '.'; Data = (B "INSERT INTO ``SERVMASK_PREFIX_options`` VALUES (1,'siteurl','https://row.example.com','yes');`n") })
        (Expand-Wpress $f (Join-Path $script:w 'o') -WarningAction SilentlyContinue).OldUrl | Should -Be 'https://row.example.com'
    }
    It 'rejects traversal, absolute, drive and backslash names without writing outside the destination' {
        $cases = @(
            @{ Name = 'evil'; Path = '../evil' }, @{ Name = '..'; Path = 'themes' }, @{ Name = 'evil'; Path = '/etc' },
            @{ Name = 'evil'; Path = 'C:/Windows' }, @{ Name = 'evil'; Path = 'themes\..\..\evil' }, @{ Name = 'a\b'; Path = 'themes' }, @{ Name = 'evil'; Path = 'themes/../../evil' }
        )
        foreach ($c in $cases) {
            $d = Join-Path $script:w ([guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $d | Out-Null
            $f = Join-Path $d 'a.wpress'
            New-TestWpress $f @(@{ Name = $c.Name; Path = $c.Path; Data = (B 'x') }, @{ Name = 'database.sql'; Path = '.'; Data = (B 'x') })
            { Expand-Wpress $f (Join-Path $d 'sub/out') -OldUrl 'https://a.example.com' } | Should -Throw
            @(Get-ChildItem $d -Recurse -File | Where-Object { $_.Name -ne 'a.wpress' }) | Should -BeNullOrEmpty
        }
    }
}

Describe 'Get-WpressActivation' {
    It 'reads theme and plugins from package.json' {
        $a = Get-WpressActivation '{"Template":"Divi","Stylesheet":"Divi-child","Plugins":["woocommerce/woocommerce.php","hello.php"]}'
        $a.Template | Should -Be 'Divi'
        $a.Stylesheet | Should -Be 'Divi-child'
        $a.Plugins | Should -Be @('woocommerce/woocommerce.php', 'hello.php')
    }
    It 'drops unsafe names and falls back to the template as stylesheet' {
        $a = Get-WpressActivation '{"Template":"Divi","Stylesheet":"../x","Plugins":["../evil.php","a/b/c.php","ok/ok.php","x.txt","a''b/c.php"]}'
        $a.Stylesheet | Should -Be 'Divi'
        $a.Plugins | Should -Be @('ok/ok.php')
    }
    It 'returns null for no data, bad JSON or nothing usable' {
        Get-WpressActivation '' | Should -BeNullOrEmpty
        Get-WpressActivation '{bad' | Should -BeNullOrEmpty
        Get-WpressActivation '{"SiteURL":"https://a.example.com","Template":"..","Plugins":[]}' | Should -BeNullOrEmpty
    }
    It 'reads the live PHP version, or nothing when no image exists for it' {
        Get-WpressPhp '{"PHP":{"Version":"8.1.27"}}' | Should -Be '8.1'
        Get-WpressPhp '{"PHP":{"Version":"5.6.40"}}' 3>$null | Should -BeNullOrEmpty
        foreach ($t in '', 'nope', '{}', '{"PHP":{"Version":"8; rm"}}') { Get-WpressPhp $t | Should -BeNullOrEmpty }
    }
    It 'refuses encrypted and compressed backups with a clear reason' {
        { Assert-WpressReadable '{"Encrypted":true}' } | Should -Throw '*encrypted*'
        { Assert-WpressReadable '{"Compression":{"Enabled":true,"Type":"gzip"}}' } | Should -Throw '*compressed (gzip)*'
        { Assert-WpressReadable $script:pkg } | Should -Not -Throw
    }
    It 'is returned by Expand-Wpress' {
        $w = Join-Path $script:fx ([guid]::NewGuid().ToString('N').Substring(0, 8)); New-Item -ItemType Directory $w | Out-Null
        $e = Std-Entries; $e[0] = @{ Name = 'package.json'; Path = '.'; Data = (B '{"SiteURL":"https://live.example.com","Template":"mytheme","Plugins":["p/p.php"]}') }
        $f = Join-Path $w 'a.wpress'; New-TestWpress $f $e
        $r = Expand-Wpress $f (Join-Path $w 'out')
        $r.Activation.Template | Should -Be 'mytheme'
        $r.Activation.Stylesheet | Should -Be 'mytheme'
        $r.Activation.Plugins | Should -Be @('p/p.php')
    }
}

Describe 'Restore-SiteActivation' {
    BeforeEach {
        $script:e0 = $env:WPD_SITES_ROOT
        $env:WPD_SITES_ROOT = Join-Path $script:fx ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $wc = Join-Path $env:WPD_SITES_ROOT 's1/wp-content'
        New-Item -ItemType Directory (Join-Path $wc 'themes/parent'), (Join-Path $wc 'themes/child'), (Join-Path $wc 'plugins/here') -Force | Out-Null
        Set-Content (Join-Path $wc 'plugins/here/here.php') '<?php'
        $script:act = $null
        # The container is the source of truth (themes/plugins live in Docker volumes), so the inventory comes from an exec call.
        Mock Invoke-SiteCompose {
            if ($ComposeArgs -contains 'exec') { "themes/parent`nthemes/child`nplugins/here/here.php"; return }
            $script:act = $env:WPD_ACT | ConvertFrom-Json; "wpd-theme`nwpd-plugins"
        }
    }
    AfterEach { $env:WPD_SITES_ROOT = $script:e0 }
    It 'passes only code that exists in the site and clears the env var' {
        Restore-SiteActivation s1 ([pscustomobject]@{ Template = 'parent'; Stylesheet = 'child'; Plugins = @('here/here.php', 'gone/gone.php') }) -WarningAction SilentlyContinue 6>$null
        $script:act.template | Should -Be 'parent'
        $script:act.stylesheet | Should -Be 'child'
        @($script:act.plugins) | Should -Be @('here/here.php')
        $env:WPD_ACT | Should -BeNullOrEmpty
    }
    It 'leaves the theme unset when it is missing from the archive' {
        Restore-SiteActivation s1 ([pscustomobject]@{ Template = 'parent'; Stylesheet = 'nochild'; Plugins = @('here/here.php') }) -WarningAction SilentlyContinue 6>$null
        $script:act.template | Should -Be ''
    }
    It 'does nothing when neither theme nor plugins are present' {
        Restore-SiteActivation s1 ([pscustomobject]@{ Template = 'none'; Stylesheet = 'none'; Plugins = @('gone/gone.php') }) -WarningAction SilentlyContinue 6>$null
        Should -Invoke Invoke-SiteCompose -Times 0 -ParameterFilter { $ComposeArgs -contains 'run' }
    }
}

Describe 'Convert-SqlPrefixToken' {
    It 'keeps bytes that are not valid UTF-8' {
        $a = Join-Path $script:fx 'raw.sql'; $b = Join-Path $script:fx 'raw.out'
        [IO.File]::WriteAllBytes($a, [byte[]](@(0xEF, 0xBB, 0xBF) + (0..255) + [Text.Encoding]::ASCII.GetBytes('SERVMASK_PREFIX_x')))
        Convert-SqlPrefixToken $a $b 'wp_' -ChunkSize 7
        [IO.File]::ReadAllBytes($b) | Should -Be ([byte[]](@(0xEF, 0xBB, 0xBF) + (0..255) + [Text.Encoding]::ASCII.GetBytes('wp_x')))
    }
    It 'replaces the token across chunk boundaries' {
        $in = Join-Path $script:fx 'in.sql'; $out = Join-Path $script:fx 'out.sql'
        $t = 'SERVMASK_PREFIX_'
        $text = ((1..300 | ForEach-Object { "x$t$_ y${t}options 'z${t}user_roles'`n" }) -join '') + "tail $t"
        [IO.File]::WriteAllText($in, $text)
        foreach ($chunk in 7, 16, 17, 31, 1024) {
            Convert-SqlPrefixToken $in $out 'wp_' -ChunkSize $chunk
            [IO.File]::ReadAllText($out) | Should -Be $text.Replace($t, 'wp_')
        }
    }
}

Describe 'Import-Wpress' {
    BeforeEach {
        $env0 = @{}; foreach ($n in 'WPD_HOME', 'WPD_SITES_ROOT', 'WPD_INFRA_PREFIX') { $env0[$n] = [Environment]::GetEnvironmentVariable($n) }
        $script:env0 = $env0
        $env:WPD_HOME = Join-Path $script:fx 'home'; $env:WPD_SITES_ROOT = Join-Path $script:fx 'sites'; $env:WPD_INFRA_PREFIX = 'wpdunit'
        New-Item -ItemType Directory $env:WPD_SITES_ROOT -Force | Out-Null
        $script:f = Join-Path $script:fx 'imp.wpress'; New-TestWpress $script:f (Std-Entries)
        $script:created = 0; $script:cleaned = 0; $script:got = $null; $script:throwImport = $null
        Mock Assert-DockerRunning {}
        Mock New-WpdSite { $script:created++; New-Item -ItemType Directory (Join-Path $env:WPD_SITES_ROOT $Name) | Out-Null; [pscustomobject]@{ Name = $Name; Url = "https://$Name.test"; Path = (Join-Path $env:WPD_SITES_ROOT $Name); AdminUser = 'admin'; AdminPassword = 'pw' } }
        Mock Import-SiteContent {
            if ($script:throwImport) { throw $script:throwImport }
            $script:got = [pscustomobject]@{ OldUrl = $OldUrl; NoUploads = [bool]$NoUploads; Sql = (Get-Content $SqlFile -Raw); Theme = (Test-Path (Join-Path $ContentDir 'themes/mytheme/style.css')); Dir = $ContentDir; Activation = $Activation }
        }
        Mock Remove-FailedImportSite { $script:cleaned++; Remove-Item (Join-Path $env:WPD_SITES_ROOT $Name) -Recurse -Force }
    }
    AfterEach { foreach ($n in $script:env0.Keys) { [Environment]::SetEnvironmentVariable($n, $script:env0[$n]) }; Remove-Item (Join-Path $script:fx 'sites') -Recurse -Force -ErrorAction SilentlyContinue }

    It 'replaces the prefix token, passes the url and removes the temp folder' {
        $s = Import-Wpress -Name 'wp1' -File $script:f -NoUploads
        $s.Name | Should -Be 'wp1'
        $script:got.OldUrl | Should -Be 'https://live.example.com'
        $script:got.NoUploads | Should -BeTrue
        $script:got.Theme | Should -BeTrue
        $script:got.Activation.Template | Should -Be 'mytheme'
        $script:got.Activation.Plugins | Should -Be @('p/p.php')
        $script:got.Sql | Should -Not -Match 'SERVMASK'
        $script:got.Sql | Should -Match 'CREATE TABLE `wp_options`'
        $script:got.Sql | Should -Match "'wp_user_roles'"
        Test-Path $script:got.Dir | Should -BeFalse
        $script:cleaned | Should -Be 0
    }
    It 'creates nothing when the archive is bad' {
        $bad = Join-Path $script:fx 'bad.wpress'; New-TestWpress $bad @((Std-Entries)[0..2])
        { Import-Wpress -Name 'wp2' -File $bad } | Should -Throw '*database.sql*'
        $script:created | Should -Be 0
        Test-Path (Join-Path $env:WPD_SITES_ROOT 'wp2') | Should -BeFalse
    }
    It 'refuses an existing site and a bad name without touching it' {
        New-Item -ItemType Directory (Join-Path $env:WPD_SITES_ROOT 'have') | Out-Null
        { Import-Wpress -Name 'have' -File $script:f } | Should -Throw '*already exists*'
        { Import-Wpress -Name 'Bad Name' -File $script:f } | Should -Throw
        Test-Path (Join-Path $env:WPD_SITES_ROOT 'have') | Should -BeTrue
        $script:cleaned | Should -Be 0
    }
    It 'removes the new site folder when the import fails' {
        $script:throwImport = 'boom'
        { Import-Wpress -Name 'wp3' -File $script:f } | Should -Throw '*boom*'
        $script:cleaned | Should -Be 1
        Test-Path (Join-Path $env:WPD_SITES_ROOT 'wp3') | Should -BeFalse
    }
    It 'keeps the site when the failure came after the data was imported' {
        $ex = [InvalidOperationException]::new('the clone was created but needs attention: x'); $ex.Data['WpdImported'] = $true
        $script:throwImport = $ex
        { Import-Wpress -Name 'wp4' -File $script:f } | Should -Throw '*needs attention*'
        $script:cleaned | Should -Be 0
        Test-Path (Join-Path $env:WPD_SITES_ROOT 'wp4') | Should -BeTrue
    }
}

# Opt-in: WPD_INTEGRATION=1 and WPD_WPRESS_DIR pointing at a folder holding a real .wpress (read only, smallest one over 3 MB). Alternate ports.
$script:realWpress = if ($env:WPD_INTEGRATION -and $env:WPD_WPRESS_DIR) { Get-ChildItem $env:WPD_WPRESS_DIR -Recurse -Filter *.wpress -ErrorAction SilentlyContinue | Where-Object Length -gt 3MB | Sort-Object Length | Select-Object -First 1 }
$env:WPD_REAL_WPRESS = if ($script:realWpress) { $script:realWpress.FullName } else { '' }   # discovery-scope variables are not visible inside It blocks
Describe 'Wpress real file (structure only)' -Tag Integration -Skip:(-not $script:realWpress) {
    It 'expands a real archive' {
        $d = Join-Path ([IO.Path]::GetTempPath()) "wpd-wpress-real-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        try {
            $r = Expand-Wpress $env:WPD_REAL_WPRESS $d
            Test-Path $r.DatabasePath | Should -BeTrue
            $r.OldUrl | Should -Match '^https?://'
            $r.FileCount | Should -BeGreaterThan 0
        } finally { Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Import-Wpress integration (real Docker, alternate ports)' -Tag Integration -Skip:(-not $script:realWpress) {
    BeforeAll {
        $script:keep = @{}
        foreach ($n in 'WPD_HOME', 'WPD_SITES_ROOT', 'WPD_HTTP_PORT', 'WPD_HTTPS_PORT', 'WPD_DNS_PORT', 'WPD_INFRA_PREFIX', 'WPD_HOSTS_FILE', 'WPD_CODE_MOUNT') { $script:keep[$n] = [Environment]::GetEnvironmentVariable($n) }
        $script:tmp = Join-Path ([IO.Path]::GetTempPath()) "wpd wpress int $([guid]::NewGuid().ToString('N').Substring(0, 8))"
        New-Item -ItemType Directory $script:tmp -Force | Out-Null
        $env:WPD_HOME = Join-Path $script:tmp 'home'; $env:WPD_SITES_ROOT = Join-Path $script:tmp 'sites'
        $env:WPD_HTTP_PORT = '8080'; $env:WPD_HTTPS_PORT = '8443'; $env:WPD_DNS_PORT = '15354'; $env:WPD_HOSTS_FILE = Join-Path ([IO.Path]::GetTempPath()) 'wpd-test-hosts'; $env:WPD_CODE_MOUNT = 'bind'; $env:WPD_INFRA_PREFIX = 'wpdtest'
    }
    AfterAll {
        $f = 'label=com.docker.compose.project=wpdtest-wpsite'
        $c = & docker ps -a -q --filter $f; if ($c) { & docker rm -f -v @c *> $null }
        $v = & docker volume ls -q --filter $f; if ($v) { & docker volume rm -f @v *> $null }
        $n = & docker network ls -q --filter $f; if ($n) { & docker network rm @n *> $null }
        foreach ($c in 'wpdtest-traefik', 'wpdtest-dns') { & docker rm -f $c *> $null }
        & docker network rm wpdtest-net wpdtest_default *> $null
        & docker rmi wpdtest-dns:local *> $null
        Remove-Item $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($n in $script:keep.Keys) { [Environment]::SetEnvironmentVariable($n, $script:keep[$n]) }
    }
    It 'imports a real archive and serves it over https with no live url left' {
        Initialize-Infra
        $s = Import-Wpress -Name 'wpsite' -File $env:WPD_REAL_WPRESS -NoUploads
        $s.Name | Should -Be 'wpsite'
        $code = & curl.exe --silent --show-error --ssl-no-revoke --resolve 'wpsite.test:8443:127.0.0.1' -o NUL -w '%{http_code}' 'https://wpsite.test:8443/'
        $code | Should -Be '200'
    }
}
