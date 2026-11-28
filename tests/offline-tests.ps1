# Offline test harness: checks syntax, dot-sources the script (main is skipped),
# exercises the pure functions with mock data, and writes examples/sample-report.html.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$script = Join-Path $root 'ad-helpdesk-report.ps1'

# 1. Syntax check
$errors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$errors)
if ($errors -and $errors.Count -gt 0) {
    $errors | ForEach-Object { Write-Host "SYNTAX ERROR: $($_.Message) (line $($_.Extent.StartLineNumber))" }
    exit 1
}
Write-Host "Syntax: OK"

# 2. Dot-source (loads functions without touching AD)
. $script
Write-Host "Dot-source: OK (AD collection skipped)"

# 3. Unit checks on the pure functions
$now = Get-Date
$fail = 0
function Check($name, $cond) { if ($cond) { Write-Host "  PASS $name" } else { Write-Host "  FAIL $name"; $script:fail++ } }

Check 'stale: never logged on'      (Test-StaleLogon -LastLogonDate $null -StaleDays 90 -Now $now)
Check 'stale: 120 days old'         (Test-StaleLogon -LastLogonDate $now.AddDays(-120) -StaleDays 90 -Now $now)
Check 'stale: 10 days old is fresh' (-not (Test-StaleLogon -LastLogonDate $now.AddDays(-10) -StaleDays 90 -Now $now))

$exp = Get-PasswordExpiryDate -PasswordLastSet $now.AddDays(-40) -MaxPasswordAge ([timespan]::FromDays(42))
Check 'expiry date math'            ([math]::Abs(($exp - $now).TotalDays - 2) -lt 0.001)
Check 'never-expires policy'        ($null -eq (Get-PasswordExpiryDate -PasswordLastSet $now -MaxPasswordAge ([timespan]::MaxValue)))
Check 'missing last-set'            ($null -eq (Get-PasswordExpiryDate -PasswordLastSet $null -MaxPasswordAge ([timespan]::FromDays(42))))

Check 'html encoding'               ((ConvertTo-HtmlEncoded '<b>&"x"</b>') -eq '&lt;b&gt;&amp;&quot;x&quot;&lt;/b&gt;')
Check 'html empty table'            ((ConvertTo-HtmlTable @()) -match 'Nothing found')

# 4. Sample report from mock data (labeled as such)
$mockExpiring = @(
    [pscustomobject]@{ SamAccountName='a.bennani';  Name='Amina Bennani';  ExpiresOn=$now.AddDays(2); DaysLeft=2 },
    [pscustomobject]@{ SamAccountName='y.tazi';     Name='Yassine Tazi';   ExpiresOn=$now.AddDays(9); DaysLeft=9 }
)
$mockLocked = @(
    [pscustomobject]@{ SamAccountName='s.idrissi'; Name='Sara Idrissi'; Enabled=$true }
)
$mockDisabled = @(
    [pscustomobject]@{ SamAccountName='old.intern'; Name='Old Intern'; LastLogonDate=$now.AddDays(-300) }
)
$mockStale = @(
    [pscustomobject]@{ Name='PC-ACC-014'; OperatingSystem='Windows 10 Pro'; LastLogonDate=$now.AddDays(-143); StaleSinceDays=143 },
    [pscustomobject]@{ Name='PC-STK-002'; OperatingSystem='Windows 11 Pro'; LastLogonDate=$null;            StaleSinceDays='never logged on' }
)
$mockPriv = @(
    [pscustomobject]@{ Group='Domain Admins'; SamAccountName='admin.oelbaz'; Name='Oussama El Baz (admin)'; ObjectClass='user' },
    [pscustomobject]@{ Group='Domain Admins'; SamAccountName='svc_backup';   Name='Backup service';         ObjectClass='user' }
)
$sections = [ordered]@{
    'Passwords expiring soon'      = $mockExpiring
    'Locked-out users'             = $mockLocked
    'Disabled users'               = $mockDisabled
    'Stale computers (90+ days)'   = $mockStale
    'Privileged group members'     = $mockPriv
}
$html = New-HtmlReport -Title 'Active Directory health report' -Subtitle 'SAMPLE generated from mock data - not a real domain' -Sections $sections
$outDir = Join-Path $root 'examples'
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path $outDir 'sample-report.html'), $html, [System.Text.UTF8Encoding]::new($false))
Check 'sample report written' (Test-Path (Join-Path $outDir 'sample-report.html'))

if ($fail -gt 0) { Write-Host "$fail test(s) failed"; exit 1 }
Write-Host "All tests passed."
