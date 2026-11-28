<#
.SYNOPSIS
    Generates a read-only Active Directory health report for helpdesk and sysadmin work.

.DESCRIPTION
    Collects the everyday AD checks a helpdesk or systems technician runs by hand,
    then exports one CSV per category plus a single HTML summary:

      - Enabled user accounts with passwords expiring soon
      - Locked-out user accounts
      - Disabled user accounts
      - Stale computer accounts (no logon for N days, default 90)
      - Members of privileged groups (Domain Admins, Enterprise Admins,
        Schema Admins, Administrators)

    The script only reads from Active Directory. It changes nothing.

    Requires the ActiveDirectory PowerShell module (RSAT), a domain-joined
    machine or a reachable domain controller, and read rights on the domain.

.EXAMPLE
    .\ad-helpdesk-report.ps1
    Runs every check with defaults and writes the report to .\ad-report-<timestamp>\

.EXAMPLE
    .\ad-helpdesk-report.ps1 -StaleDays 60 -ExpiringInDays 7 -Server dc01.contoso.local
    Custom thresholds against a specific domain controller.
#>
[CmdletBinding()]
param(
    # Folder where the CSV files and the HTML report are written.
    [string]$OutputPath = (Join-Path (Get-Location) ("ad-report-" + (Get-Date -Format 'yyyyMMdd-HHmm'))),

    # A computer is stale when its last logon is older than this many days.
    [int]$StaleDays = 90,

    # Flag passwords expiring within this many days.
    [int]$ExpiringInDays = 14,

    # Optional: domain controller to query (FQDN).
    [string]$Server,

    # Optional: OU distinguished name to limit the search, e.g. "OU=Paris,DC=contoso,DC=local".
    [string]$SearchBase
)

$ErrorActionPreference = 'Stop'


# ---------------------------------------------------------------------------
# Pure helper functions (no AD dependency, so they can be tested offline)
# ---------------------------------------------------------------------------

function Test-StaleLogon {
    # True when the last logon date is missing entirely or older than the limit.
    param(
        [AllowNull()]$LastLogonDate,
        [int]$StaleDays,
        [datetime]$Now
    )
    if ($null -eq $LastLogonDate) { return $true }
    return ([datetime]$LastLogonDate) -lt $Now.AddDays(-$StaleDays)
}

function Get-PasswordExpiryDate {
    # Expiry = PasswordLastSet + MaxPasswordAge. Null when it never expires.
    param(
        [AllowNull()]$PasswordLastSet,
        [timespan]$MaxPasswordAge
    )
    if ($null -eq $PasswordLastSet) { return $null }
    # MaxPasswordAge zero or "never" (MaxValue) means the domain policy disables expiry.
    if ($MaxPasswordAge -le [timespan]::Zero -or $MaxPasswordAge -ge [timespan]::FromDays(3650)) { return $null }
    return ([datetime]$PasswordLastSet).Add($MaxPasswordAge)
}

function ConvertTo-HtmlEncoded {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function ConvertTo-HtmlTable {
    # Renders an array of objects as an HTML table, using the first row's properties.
    param([AllowNull()][object[]]$Rows)
    if (-not $Rows -or $Rows.Count -eq 0) { return '<p class="empty">Nothing found.</p>' }
    $props = @($Rows[0].PSObject.Properties.Name)
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('<table>')
    [void]$sb.AppendLine('<thead><tr>' + (($props | ForEach-Object { '<th>' + (ConvertTo-HtmlEncoded $_) + '</th>' }) -join '') + '</tr></thead>')
    [void]$sb.AppendLine('<tbody>')
    foreach ($row in $Rows) {
        $cells = foreach ($p in $props) {
            $v = $row.$p
            if ($null -eq $v) { $v = '' } elseif ($v -is [datetime]) { $v = $v.ToString('yyyy-MM-dd HH:mm') }
            '<td>' + (ConvertTo-HtmlEncoded ([string]$v)) + '</td>'
        }
        [void]$sb.AppendLine('<tr>' + ($cells -join '') + '</tr>')
    }
    [void]$sb.AppendLine('</tbody></table>')
    return $sb.ToString()
}

function New-HtmlReport {
    # Builds the full HTML summary page from named sections.
    param(
        [string]$Title,
        [string]$Subtitle,
        [AllowEmptyCollection()][System.Collections.Specialized.OrderedDictionary]$Sections
    )
    $css = @'
<style>
body { font-family: "Segoe UI", Arial, sans-serif; margin: 2em; color: #222; }
h1 { margin-bottom: 0; }
.subtitle { color: #666; margin-top: .2em; }
h2 { margin-top: 1.6em; border-bottom: 2px solid #ddd; padding-bottom: .2em; }
table { border-collapse: collapse; width: 100%; font-size: .92em; }
th, td { border: 1px solid #ccc; padding: 6px 9px; text-align: left; }
th { background: #f2f2f2; }
tr:nth-child(even) { background: #fafafa; }
.empty { color: #2a7d2a; font-style: italic; }
.summary li { margin: .15em 0; }
</style>
'@
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">')
    [void]$sb.AppendLine('<title>' + (ConvertTo-HtmlEncoded $Title) + '</title>')
    [void]$sb.AppendLine($css)
    [void]$sb.AppendLine('</head><body>')
    [void]$sb.AppendLine('<h1>' + (ConvertTo-HtmlEncoded $Title) + '</h1>')
    [void]$sb.AppendLine('<p class="subtitle">' + (ConvertTo-HtmlEncoded $Subtitle) + '</p>')
    [void]$sb.AppendLine('<h2>Summary</h2><ul class="summary">')
    foreach ($key in $Sections.Keys) {
        $count = @($Sections[$key]).Count
        [void]$sb.AppendLine('<li>' + (ConvertTo-HtmlEncoded $key) + ': <strong>' + $count + '</strong></li>')
    }
    [void]$sb.AppendLine('</ul>')
    foreach ($key in $Sections.Keys) {
        [void]$sb.AppendLine('<h2>' + (ConvertTo-HtmlEncoded $key) + '</h2>')
        [void]$sb.AppendLine((ConvertTo-HtmlTable @($Sections[$key])))
    }
    [void]$sb.AppendLine('</body></html>')
    return $sb.ToString()
}


# ---------------------------------------------------------------------------
# Main: AD collection. Skipped when the file is dot-sourced (offline tests).
# ---------------------------------------------------------------------------

$script:DotSourced = ($MyInvocation.InvocationName -eq '.')
if ($script:DotSourced) { return }

try {
    Import-Module ActiveDirectory -ErrorAction Stop
}
catch {
    Write-Error @"
The ActiveDirectory module is not available on this machine.
Install RSAT first:
  - Windows 10/11:  Settings > Optional features > Add a feature > "RSAT: Active Directory Domain Services and Lightweight Directory Services Tools"
  - Windows Server: Install-WindowsFeature RSAT-AD-PowerShell
Then run this script again from a domain-joined machine (or with -Server pointing at a domain controller).
"@
    exit 1
}

$adParams = @{}
if ($Server)     { $adParams['Server'] = $Server }
if ($SearchBase) { $adParams['SearchBase'] = $SearchBase }

$now = Get-Date
Write-Host "Reading Active Directory... (this can take a while on large domains)"

$policy       = Get-ADDefaultDomainPasswordPolicy @adParams
$maxPwdAge    = $policy.MaxPasswordAge
$domainName   = (Get-ADDomain @adParams).DNSRoot

$users = Get-ADUser -Filter * -Properties Enabled, LockedOut, PasswordLastSet, PasswordNeverExpires, LastLogonDate @adParams
$computers = Get-ADComputer -Filter * -Properties Enabled, LastLogonDate, OperatingSystem @adParams

# --- Locked-out users ------------------------------------------------------
$lockedUsers = @($users | Where-Object { $_.LockedOut } | Sort-Object SamAccountName | ForEach-Object {
    [pscustomobject]@{
        SamAccountName = $_.SamAccountName
        Name           = $_.Name
        Enabled        = $_.Enabled
    }
})

# --- Disabled users ----------------------------------------------------------
$disabledUsers = @($users | Where-Object { -not $_.Enabled } | Sort-Object SamAccountName | ForEach-Object {
    [pscustomobject]@{
        SamAccountName = $_.SamAccountName
        Name           = $_.Name
        LastLogonDate  = $_.LastLogonDate
    }
})

# --- Passwords expiring soon --------------------------------------------------
$expiringPasswords = @($users | Where-Object { $_.Enabled -and -not $_.PasswordNeverExpires } | ForEach-Object {
    $expiry = Get-PasswordExpiryDate -PasswordLastSet $_.PasswordLastSet -MaxPasswordAge $maxPwdAge
    if ($expiry -and $expiry -le $now.AddDays($ExpiringInDays)) {
        [pscustomobject]@{
            SamAccountName = $_.SamAccountName
            Name           = $_.Name
            ExpiresOn      = $expiry
            DaysLeft       = [math]::Max(0, [math]::Round(($expiry - $now).TotalDays))
        }
    }
} | Sort-Object ExpiresOn)

# --- Stale computers ----------------------------------------------------------
$staleComputers = @($computers | Where-Object { $_.Enabled -and (Test-StaleLogon -LastLogonDate $_.LastLogonDate -StaleDays $StaleDays -Now $now) } | Sort-Object Name | ForEach-Object {
    [pscustomobject]@{
        Name           = $_.Name
        OperatingSystem = $_.OperatingSystem
        LastLogonDate  = $_.LastLogonDate
        StaleSinceDays = if ($_.LastLogonDate) { [math]::Round(($now - $_.LastLogonDate).TotalDays) } else { 'never logged on' }
    }
})

# --- Privileged group members -------------------------------------------------
$privGroups = @('Domain Admins', 'Enterprise Admins', 'Schema Admins', 'Administrators')
$privMembers = @()
foreach ($groupName in $privGroups) {
    try {
        $members = Get-ADGroupMember -Identity $groupName -Recursive @adParams -ErrorAction Stop
        foreach ($m in $members) {
            $privMembers += [pscustomobject]@{
                Group          = $groupName
                SamAccountName = $m.SamAccountName
                Name           = $m.Name
                ObjectClass    = $m.objectClass
            }
        }
    }
    catch {
        Write-Warning "Could not read group '$groupName': $($_.Exception.Message)"
    }
}
$privMembers = @($privMembers | Sort-Object Group, SamAccountName -Unique)

# --- Export --------------------------------------------------------------------
New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null

$sections = [ordered]@{
    'Passwords expiring soon' = $expiringPasswords
    'Locked-out users'        = $lockedUsers
    'Disabled users'          = $disabledUsers
    "Stale computers ($StaleDays+ days)" = $staleComputers
    'Privileged group members' = $privMembers
}

$sections.GetEnumerator() | ForEach-Object {
    $fileName = ($_.Key -replace '[^a-zA-Z0-9]+', '-').Trim('-').ToLower() + '.csv'
    $_.Value | Export-Csv -NoTypeInformation -Encoding UTF8 -Path (Join-Path $OutputPath $fileName)
}

$subtitle = "Domain: $domainName - generated $($now.ToString('yyyy-MM-dd HH:mm')) - read-only report, nothing was changed"
$html = New-HtmlReport -Title 'Active Directory health report' -Subtitle $subtitle -Sections $sections
$htmlPath = Join-Path $OutputPath 'ad-report.html'
[System.IO.File]::WriteAllText($htmlPath, $html, [System.Text.UTF8Encoding]::new($false))

Write-Host ''
Write-Host "Report written to $OutputPath"
foreach ($key in $sections.Keys) {
    Write-Host ("  {0}: {1}" -f $key, @($sections[$key]).Count)
}
