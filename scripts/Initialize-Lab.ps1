#Requires -Version 5.1

# Runs on DC01 through Azure Run Command as CORP\Administrator after APP01 joins the domain.
# Installs the lab script in C:\Lab and builds the healthy starting state.

param(
    [Parameter(Mandatory)]
    [string]$LabScriptBase64
)

$ErrorActionPreference = 'Stop'

# Active Directory Web Services can start a few minutes after the DC itself.
$deadline = (Get-Date).AddMinutes(20)
while ($true) {
    try {
        Import-Module ActiveDirectory
        Get-ADDomain -Identity 'corp.example.test' | Out-Null
        break
    } catch {
        if ((Get-Date) -gt $deadline) { throw "Active Directory didn't answer within 20 minutes: $_" }
        Start-Sleep -Seconds 20
    }
}

# Let DC01 resolve Azure and internet names through Azure's platform DNS.
if (-not ((Get-DnsServerForwarder).IPAddress | Where-Object { $_.IPAddressToString -eq '168.63.129.16' })) {
    Add-DnsServerForwarder -IPAddress '168.63.129.16'
}

New-Item -ItemType Directory -Path 'C:\Lab' -Force | Out-Null
[System.IO.File]::WriteAllBytes('C:\Lab\Invoke-Lab.ps1', [System.Convert]::FromBase64String($LabScriptBase64))

$deadline = (Get-Date).AddMinutes(20)
while (-not (Get-ADComputer -LDAPFilter '(sAMAccountName=APP01$)')) {
    if ((Get-Date) -gt $deadline) { throw 'APP01 has no computer account in the domain after 20 minutes.' }
    Start-Sleep -Seconds 20
}

# APP01 restarts about a minute after joining. Wait for that restart, then for remote management.
Start-Sleep -Seconds 180
$deadline = (Get-Date).AddMinutes(15)
while (-not (Test-WSMan -ComputerName APP01 -ErrorAction SilentlyContinue)) {
    if ((Get-Date) -gt $deadline) { throw 'APP01 did not accept remote management within 15 minutes.' }
    Start-Sleep -Seconds 20
}

& 'C:\Lab\Invoke-Lab.ps1' -Action Reset
Write-Output 'The lab is ready. Connect to DC01 and run C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1.'
