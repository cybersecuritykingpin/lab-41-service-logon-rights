#Requires -Version 5.1

# Runs on DC01 through Azure Run Command as CORP\Administrator. Creates the svc_sql account that
# SQL Server on APP01 runs as.

param(
    [Parameter(Mandatory)]
    [string]$ServicePassword
)

$ErrorActionPreference = 'Stop'

$deadline = (Get-Date).AddMinutes(20)
while ($true) {
    try {
        Import-Module ActiveDirectory
        $domain = Get-ADDomain -Identity 'corp.example.test'
        break
    } catch {
        if ((Get-Date) -gt $deadline) { throw "Active Directory didn't answer within 20 minutes: $_" }
        Start-Sleep -Seconds 20
    }
}

$root = "OU=Corp,$($domain.DistinguishedName)"
foreach ($ou in @(
        @{ Name = 'Corp'; Path = $domain.DistinguishedName }
        @{ Name = 'Servers'; Path = $root }
        @{ Name = 'Service Accounts'; Path = $root }
    )) {
    if (-not (Get-ADOrganizationalUnit -LDAPFilter "(ou=$($ou.Name))" -SearchBase $ou.Path -SearchScope OneLevel)) {
        New-ADOrganizationalUnit -Name $ou.Name -Path $ou.Path -ProtectedFromAccidentalDeletion $true
    }
}

$password = ConvertTo-SecureString $ServicePassword -AsPlainText -Force
if (-not (Get-ADUser -LDAPFilter '(sAMAccountName=svc_sql)')) {
    New-ADUser -Name 'svc_sql' -SamAccountName 'svc_sql' -UserPrincipalName 'svc_sql@corp.example.test' `
        -Path "OU=Service Accounts,$root" -Description 'Runs SQL Server Express on APP01' `
        -AccountPassword $password -Enabled $true -PasswordNeverExpires $true -CannotChangePassword $true
} else {
    Set-ADAccountPassword -Identity 'svc_sql' -Reset -NewPassword $password
}
Write-Output 'CORP\svc_sql is ready.'
