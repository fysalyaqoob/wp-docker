BeforeAll {
    $src = Get-Content (Join-Path $PSScriptRoot '../wpd.ps1') -Raw
    Invoke-Expression ([regex]::Match($src, '(?s)function Read-SiteArgs.*?\r?\n}\r?\n').Value)
    Invoke-Expression ([regex]::Match($src, '(?s)function Read-CloneArgs.*?\r?\n}\r?\n').Value)
}
Describe 'Read-SiteArgs' {
    It 'accepts --php and --force together with a name' {
        $r = Read-SiteArgs @('acme', '--php', '8.2', '--force')
        $r.Name | Should -Be 'acme'; $r.Php | Should -Be '8.2'; $r.Force | Should -BeTrue
    }
    It 'rejects unknown options' { { Read-SiteArgs @('acme', '--nope') } | Should -Throw '*Unknown option*' }
    It '--bind-code selects shared folders, otherwise the setting decides' {
        (Read-SiteArgs @('acme', '--bind-code')).CodeMount | Should -Be 'bind'
        (Read-SiteArgs @('acme')).CodeMount | Should -BeNullOrEmpty
    }
}
Describe 'Read-CloneArgs' {
    It '--bind-code works with --wpress and --no-uploads' {
        $r = Read-CloneArgs @('acme', '--wpress', 'a.wpress', '--no-uploads', '--bind-code')
        $r.CodeMount | Should -Be 'bind'; $r.NoUploads | Should -BeTrue; $r.Wpress | Should -Be 'a.wpress'
        (Read-CloneArgs @('acme', '--wpress', 'a.wpress')).CodeMount | Should -BeNullOrEmpty
    }
    It 'accepts --php for clones and rejects missing value' {
        $r = Read-CloneArgs @('acme', '--wpress', 'a.wpress', '--php', '8.1')
        $r.Php | Should -Be '8.1'
        (Read-CloneArgs @('acme', '--wpress', 'a.wpress')).Php | Should -BeNullOrEmpty
        { Read-CloneArgs @('acme', '--wpress', 'a.wpress', '--php') } | Should -Throw '*--php needs a version*'
    }
}
