# ad-helpdesk-report

A read-only PowerShell tool that turns the everyday Active Directory checks of a
helpdesk / sysadmin job into one command and one HTML report.

No third-party modules, no installers: only the RSAT `ActiveDirectory` module
that Windows admins already use. **The script changes nothing in AD — it only reads.**

## What it reports

| Check | Question it answers |
|---|---|
| Passwords expiring soon | Who should I warn before they get locked out next week? |
| Locked-out users | Who is stuck right now? |
| Disabled users | Which accounts are disabled (and when did they last log on)? |
| Stale computers | Which machines have not logged on for 90+ days and may be safe to clean up? |
| Privileged group members | Who is in Domain Admins / Enterprise Admins / Schema Admins / Administrators? |

Output: one CSV per check plus a single `ad-report.html` summary you can open
or send. See [examples/sample-report.html](examples/sample-report.html) for a
report generated from mock data (clearly labeled as such — not a real domain).

## Requirements

- Windows 10/11 or Windows Server with the **RSAT: Active Directory** tools
  (`Settings > Optional features > Add a feature`, or
  `Install-WindowsFeature RSAT-AD-PowerShell` on Server)
- A domain-joined machine, or network access to a domain controller (`-Server`)
- Read permissions on the domain (any standard domain user can read most of this)

No admin rights are needed for the report itself.

## Quick start

```powershell
.\ad-helpdesk-report.ps1
```

Writes everything to `.\ad-report-<timestamp>\`.

```powershell
.\ad-helpdesk-report.ps1 -StaleDays 60 -ExpiringInDays 7 -Server dc01.contoso.local
```

### Parameters

| Parameter | Default | Meaning |
|---|---|---|
| `-OutputPath` | `.\ad-report-<timestamp>` | Where CSVs and the HTML report go |
| `-StaleDays` | `90` | Computers with no logon for this many days are "stale" |
| `-ExpiringInDays` | `14` | Flag passwords expiring within this window |
| `-Server` | *(automatic)* | Domain controller to query (FQDN) |
| `-SearchBase` | *(whole domain)* | Limit the search to one OU, e.g. `"OU=Paris,DC=contoso,DC=local"` |

## How it works

- Password expiry is computed as `PasswordLastSet + MaxPasswordAge` from the
  domain password policy (`Get-ADDefaultDomainPasswordPolicy`).
- Stale computers use `LastLogonDate` (the `lastLogonTimestamp` attribute). It
  replicates between domain controllers only every ~14 days, so treat the exact
  day count as an approximation, which is fine for cleanup decisions.
- Privileged groups are read recursively, so nested group members are included.

## Honest limits

- **Not a real-time tool**: `lastLogonTimestamp` replication delay (above) means
  a machine used 5 days ago can still look slightly stale.
- Fine-grained password policies are not evaluated; only the default domain policy is used.
- Large domains (tens of thousands of objects) can take a few minutes to read.
- The report logic is unit-tested offline (`tests/offline-tests.ps1`, run with
  PowerShell 7 — see below). As with any script you download: **read it first,
  and try it on a test OU (`-SearchBase`) before pointing it at a whole domain.**

## Running the offline tests

The AD collection and the report logic are separate, so the logic can be tested
without a domain:

```powershell
pwsh -File tests/offline-tests.ps1
```

This syntax-checks the main script, exercises the pure functions (stale-date
logic, password-expiry math, HTML generation) against mock data, and regenerates
`examples/sample-report.html`.

## Roadmap

- Optional email of the HTML report (scheduled weekly run)
- CSV columns tuned for direct import into GLPI (asset/ticket tool)
- Fine-grained password policy support

## License

MIT — see [LICENSE](LICENSE). Built by [Oussama El Baz](https://github.com/oussama-elbaz),
network and IT support engineer, from real helpdesk work with Active Directory and GLPI.
