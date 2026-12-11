#Requires -Version 5.1
#Requires -RunAsAdministrator

# Runs on APP01 through Azure Run Command. Waits for DC01 to finish promotion, joins
# corp.example.test, and schedules a restart.

param(
    [Parameter(Mandatory)]
    [string]$DomainAdministratorPassword
)

$ErrorActionPreference = 'Stop'
$domainName = 'corp.example.test'
$computer = Get-CimInstance -ClassName Win32_ComputerSystem

if ($computer.Name -ne 'APP01') {
    throw 'This script only runs on APP01.'
}

if ($computer.PartOfDomain) {
    if ($computer.Domain -ne $domainName) {
        throw "APP01 is joined to $($computer.Domain), not $domainName."
    }
    Write-Output 'APP01 is already joined to the lab domain.'
    return
}

$credential = [pscredential]::new(
    'CORP\Administrator',
    (ConvertTo-SecureString $DomainAdministratorPassword -AsPlainText -Force)
)

# DC01 restarts after promotion, so the domain can take several minutes to answer.
$deadline = (Get-Date).AddMinutes(45)
$lastError = $null
while ((Get-Date) -lt $deadline) {
    try {
        Resolve-DnsName -Name "_ldap._tcp.dc._msdcs.$domainName" -Type SRV -DnsOnly | Out-Null
        Add-Computer -DomainName $domainName -Credential $credential -Force
        shutdown.exe /r /t 60 /c 'Finishing domain join' | Out-Null
        Write-Output 'APP01 joined the lab domain and restarts in one minute.'
        return
    } catch {
        $lastError = $_
        Start-Sleep -Seconds 30
    }
}

throw "APP01 couldn't join $domainName within 45 minutes. Last error: $lastError"
