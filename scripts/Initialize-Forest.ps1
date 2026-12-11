#Requires -Version 5.1
#Requires -RunAsAdministrator

# Runs on DC01 through Azure Run Command. Installs AD DS and DNS, creates corp.example.test,
# and schedules the restart that finishes promotion.

param(
    [Parameter(Mandatory)]
    [string]$DomainAdministratorPassword,
    [Parameter(Mandatory)]
    [string]$RestoreModePassword
)

$ErrorActionPreference = 'Stop'
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
$domainName = 'corp.example.test'
$isLabDomainController = $computer.Domain -eq $domainName -and $computer.DomainRole -eq 5

if ($computer.Name -ne 'DC01' -or
    (-not $isLabDomainController -and ($computer.PartOfDomain -or $computer.DomainRole -ne 2))) {
    throw 'This bootstrap only runs on the standalone DC01 or its promoted lab domain controller.'
}

if ($isLabDomainController) {
    Write-Output 'The lab forest already exists.'
    return
}

$administrator = Get-LocalUser | Where-Object { $_.SID.Value.EndsWith('-500') }
$administratorPassword = ConvertTo-SecureString $DomainAdministratorPassword -AsPlainText -Force
$restorePassword = ConvertTo-SecureString $RestoreModePassword -AsPlainText -Force

# The built-in Administrator becomes CORP\Administrator after promotion.
Set-LocalUser -SID $administrator.SID -Password $administratorPassword
Enable-LocalUser -SID $administrator.SID

$features = Install-WindowsFeature -Name AD-Domain-Services, GPMC -IncludeManagementTools
if (-not $features.Success) {
    throw 'AD DS or Group Policy Management failed to install.'
}

Install-ADDSForest -DomainName $domainName -DomainNetbiosName 'CORP' `
    -InstallDns -CreateDnsDelegation:$false -SafeModeAdministratorPassword $restorePassword `
    -NoRebootOnCompletion -Force | Out-Null

# Restart after Run Command reports success, so Azure records the result first.
shutdown.exe /r /t 60 /c 'Finishing domain controller promotion' | Out-Null
Write-Output 'The lab forest was installed. DC01 restarts in one minute to finish promotion.'
