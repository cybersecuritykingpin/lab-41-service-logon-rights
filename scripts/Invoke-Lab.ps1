#Requires -Version 5.1
#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, GroupPolicy

<#
.SYNOPSIS
    Lab 41: A service won't start. Breaks, resets, and verifies SQL Server Express on APP01.

.EXAMPLE
    C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
    C:\Lab\Invoke-Lab.ps1 -Action Verify
    C:\Lab\Invoke-Lab.ps1 -Action Reset
#>

param(
    [Parameter(Mandatory)]
    [ValidateSet('Reset', 'Break', 'Verify')]
    [string]$Action,

    [ValidateRange(1, 2)]
    [int]$Scenario
)

$ErrorActionPreference = 'Stop'
$expectedDomain = 'corp.example.test'
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
if ($computer.Name -ne 'DC01' -or $computer.Domain -ne $expectedDomain -or $computer.DomainRole -ne 5) {
    throw 'Run this script on DC01, the lab domain controller.'
}
if ($Action -eq 'Break' -and -not $Scenario) {
    throw 'Choose a scenario: -Scenario 1 or 2.'
}

$domain = Get-ADDomain -Identity $expectedDomain
$domainDn = $domain.DistinguishedName
$root = "OU=Corp,$domainDn"
$servers = "OU=Servers,$root"
$stateFile = 'C:\Lab\state.json'

$serviceAccount = 'svc_sql'
$serviceName = 'MSSQL$SQLEXPRESS'
$rightsGpo = 'Corp Server Rights'
$allServicesSid = 'S-1-5-80-0'
$securityExtension = '[{827D319E-6EAC-11D2-A4EA-00C04F79F83A}{803E14A0-B4FB-11D0-A0D0-00A0C90F574B}]'

$tickets = @{
    1 = @'
TICKET 1 - Accounting database is down
From: Accounting
The accounting app can't reach its database on APP01 since this morning. Last night the
security team "standardized" server user rights in a GPO. SQL Server (SQLEXPRESS) won't
start. Get the database running, and make sure the fix survives the next Group Policy
refresh and reboot.
'@
    2 = @'
TICKET 2 - Database didn't come back after maintenance
From: Accounting
After last night's maintenance APP01 restarted, and SQL Server (SQLEXPRESS) won't start.
The security team says they only did their quarterly service account password rotation.
Get the database running again, still as svc_sql.
'@
}

function Write-Pass([string]$Message) { Write-Host "PASS  $Message" -ForegroundColor Green }
function Write-Fail([string]$Message) { Write-Host "FAIL  $Message" -ForegroundColor Red }
function Write-Hint([string]$Message) { Write-Host "      $Message" -ForegroundColor Yellow }

function New-LabPassword {
    $bytes = [byte[]]::new(15)
    $generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $generator.GetBytes($bytes) } finally { $generator.Dispose() }
    'Lab41!' + [Convert]::ToBase64String($bytes).Replace('/', 'x').Replace('+', 'y')
}

# Security settings, such as user rights, live in the GPO's GptTmpl.inf in SYSVOL. Writing one
# by hand means registering the Security client-side extension and raising the GPO version.
function Set-GpoSecuritySetting([guid]$GpoId, [string]$Section, [hashtable]$Values) {
    $policyFolder = "C:\Windows\SYSVOL\domain\Policies\{$GpoId}"
    $secEdit = Join-Path $policyFolder 'Machine\Microsoft\Windows NT\SecEdit'
    $template = Join-Path $secEdit 'GptTmpl.inf'
    New-Item -ItemType Directory -Path $secEdit -Force | Out-Null

    $lines = if (Test-Path $template) {
        @(Get-Content -Path $template -Encoding Unicode)
    } else {
        @('[Unicode]', 'Unicode=yes', '[Version]', 'signature="$CHICAGO$"', 'Revision=1')
    }

    $sections = [ordered]@{}
    $current = $null
    foreach ($line in $lines) {
        if ($line -match '^\s*\[(.+)\]\s*$') {
            $current = $Matches[1]
            if (-not $sections.Contains($current)) { $sections[$current] = [System.Collections.Generic.List[string]]::new() }
        } elseif ($current -and $line.Trim()) {
            $sections[$current].Add($line)
        }
    }
    if (-not $sections.Contains($Section)) { $sections[$Section] = [System.Collections.Generic.List[string]]::new() }
    foreach ($key in $Values.Keys) {
        $existing = $sections[$Section] | Where-Object { $_ -match "^\s*$([regex]::Escape($key))\s*=" }
        foreach ($entry in @($existing)) { [void]$sections[$Section].Remove($entry) }
        $sections[$Section].Add("$key = $($Values[$key])")
    }

    $output = foreach ($name in $sections.Keys) { "[$name]"; $sections[$name] }
    Set-Content -Path $template -Value $output -Encoding Unicode

    $container = "CN={$GpoId},CN=Policies,CN=System,$domainDn"
    $object = Get-ADObject -Identity $container -Properties versionNumber, gPCMachineExtensionNames
    $extensions = @([regex]::Matches([string]$object.gPCMachineExtensionNames, '\[[^\]]+\]') | ForEach-Object Value)
    if ($extensions -notcontains $securityExtension) { $extensions += $securityExtension }
    $version = [int]$object.versionNumber + 1
    Set-ADObject -Identity $container -Replace @{
        versionNumber            = $version
        gPCMachineExtensionNames = (($extensions | Sort-Object) -join '')
    }

    $gptIni = Join-Path $policyFolder 'gpt.ini'
    $ini = if (Test-Path $gptIni) { Get-Content $gptIni } else { @('[General]') }
    if ($ini -match '^\s*Version\s*=') {
        $ini = $ini -replace '^\s*Version\s*=.*$', "Version=$version"
    } else {
        $ini += "Version=$version"
    }
    Set-Content -Path $gptIni -Value $ini -Encoding ASCII
}

function Get-GpoTemplatePath {
    $gpo = Get-GPO -Name $rightsGpo
    "C:\Windows\SYSVOL\domain\Policies\{$($gpo.Id)}\Machine\Microsoft\Windows NT\SecEdit\GptTmpl.inf"
}

function Get-ServiceLogonSids {
    $template = Get-GpoTemplatePath
    if (-not (Test-Path $template)) { return @() }
    $line = Get-Content -Path $template -Encoding Unicode | Where-Object { $_ -match '^\s*SeServiceLogonRight\s*=' }
    if (-not $line) { return @() }
    @(($line -split '=', 2)[1].Split(',') | ForEach-Object { $_.Trim().TrimStart('*') } | Where-Object { $_ })
}

function Invoke-OnApp01([scriptblock]$Script, [object[]]$Arguments = @()) {
    Invoke-Command -ComputerName APP01 -ScriptBlock $Script -ArgumentList $Arguments
}

function Restart-SqlOnApp01 {
    Invoke-OnApp01 -Arguments $serviceName -Script {
        param($ServiceName)
        gpupdate.exe /target:computer /force /wait:120 | Out-Null
        $errorText = $null
        try {
            Restart-Service -Name $ServiceName -Force -ErrorAction Stop
            Start-Sleep -Seconds 10
        } catch {
            $errorText = $_.Exception.Message
        }
        $service = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'"
        [pscustomobject]@{ State = $service.State; StartName = $service.StartName; Error = $errorText }
    }
}

function Reset-Lab {
    $account = Get-ADUser -LDAPFilter "(sAMAccountName=$serviceAccount)"
    if (-not $account) { throw "$serviceAccount doesn't exist. Check the create-service-account Run Command." }

    $gpo = Get-GPO -All | Where-Object DisplayName -eq $rightsGpo
    if ($gpo) { Remove-GPO -Guid $gpo.Id | Out-Null }
    $gpo = New-GPO -Name $rightsGpo -Comment 'Standard user rights for servers.'
    # Defining a user right in a GPO replaces the local list, so it must name every account that needs it.
    Set-GpoSecuritySetting $gpo.Id 'Privilege Rights' @{ SeServiceLogonRight = "*$allServicesSid,*$($account.SID.Value)" }
    New-GPLink -Name $rightsGpo -Target $servers -LinkEnabled Yes | Out-Null

    $app01 = Get-ADComputer -LDAPFilter '(sAMAccountName=APP01$)'
    if ($app01.DistinguishedName -ne "CN=APP01,$servers") {
        Move-ADObject -Identity $app01.DistinguishedName -TargetPath $servers
    }

    $password = New-LabPassword
    Set-ADAccountPassword -Identity $serviceAccount -Reset -NewPassword (ConvertTo-SecureString $password -AsPlainText -Force)
    Enable-ADAccount -Identity $serviceAccount
    Unlock-ADAccount -Identity $serviceAccount

    Invoke-OnApp01 -Arguments $serviceName, "CORP\$serviceAccount", $password -Script {
        param($ServiceName, $User, $Password)
        $service = Get-CimInstance Win32_Service -Filter "Name='$ServiceName'"
        if (-not $service) { throw "$ServiceName isn't installed on APP01. Check the install-sql Run Command." }
        $result = Invoke-CimMethod -InputObject $service -MethodName Change -Arguments @{ StartName = $User; StartPassword = $Password }
        if ($result.ReturnValue -ne 0) { throw "Couldn't set the SQL Server logon account (code $($result.ReturnValue))." }
        Set-Service -Name $ServiceName -StartupType Automatic
    }

    $state = Restart-SqlOnApp01
    Set-Content -Path $stateFile -Value (@{ Scenario = 0 } | ConvertTo-Json)
    if ($state.State -ne 'Running') { throw "SQL Server didn't start after reset: $($state.Error)" }
    Write-Output 'Reset complete. SQL Server runs on APP01 as svc_sql.'
}

function Invoke-Break([int]$Number) {
    Reset-Lab | Out-Null

    switch ($Number) {
        1 {
            $gpo = Get-GPO -Name $rightsGpo
            Set-GpoSecuritySetting $gpo.Id 'Privilege Rights' @{ SeServiceLogonRight = "*$allServicesSid" }
        }
        2 {
            Set-ADAccountPassword -Identity $serviceAccount -Reset `
                -NewPassword (ConvertTo-SecureString (New-LabPassword) -AsPlainText -Force)
        }
    }

    Restart-SqlOnApp01 | Out-Null
    Set-Content -Path $stateFile -Value (@{ Scenario = $Number } | ConvertTo-Json)
    Write-Output ''
    Write-Output $tickets[$Number]
    Write-Output ''
    Write-Output 'Investigate on APP01: services.msc, Event Viewer > Windows Logs > System, and gpresult.'
    Write-Output 'When you think it''s fixed, run:  C:\Lab\Invoke-Lab.ps1 -Action Verify'
}

function Test-Lab {
    $scenario = 0
    if (Test-Path $stateFile) { $scenario = (Get-Content $stateFile -Raw | ConvertFrom-Json).Scenario }
    if ($scenario) { Write-Output "Checking scenario $scenario." }
    $failed = 0

    $link = (Get-GPInheritance -Target $servers).GpoLinks | Where-Object DisplayName -eq $rightsGpo
    $sids = Get-ServiceLogonSids
    if ($link -and $link.Enabled -and $sids -contains $allServicesSid) {
        Write-Pass "$rightsGpo is still linked to Servers and still defines Log on as a service."
    } else {
        Write-Fail "$rightsGpo must stay linked and keep defining Log on as a service, including NT SERVICE\ALL SERVICES."
        Write-Hint 'Unlinking a security GPO to get one service running isn''t an acceptable fix.'
        $failed++
    }

    $serviceSid = (Get-ADUser -Identity $serviceAccount).SID.Value
    if ($sids -contains $serviceSid) {
        Write-Pass "$rightsGpo grants Log on as a service to $serviceAccount."
    } elseif ($scenario -eq 1) {
        Write-Fail "$rightsGpo doesn't grant Log on as a service to $serviceAccount."
        Write-Hint 'A right granted only in Local Security Policy is overwritten at the next policy refresh.'
        $failed++
    }

    try {
        $state = Restart-SqlOnApp01
    } catch {
        Write-Fail "DC01 couldn't reach APP01: $($_.Exception.Message)"
        throw 'Verification stopped. Make sure APP01 is running, then rerun Verify.'
    }

    if ($state.StartName -notmatch "\\$serviceAccount$") {
        Write-Fail "SQL Server now logs on as $($state.StartName). It must run as CORP\$serviceAccount."
        $failed++
    } else {
        Write-Pass "SQL Server is configured to log on as CORP\$serviceAccount."
    }

    if ($state.State -eq 'Running') {
        Write-Pass 'SQL Server restarted after a forced policy refresh, and it''s running.'
    } else {
        Write-Fail "SQL Server is $($state.State) after a policy refresh and restart: $($state.Error)"
        Write-Hint 'On APP01, look in the System log for Service Control Manager events 7038 and 7041.'
        $failed++
    }

    $admins = Invoke-OnApp01 -Script { (Get-LocalGroupMember -Group Administrators).Name }
    if ($admins -match "\\$serviceAccount$") {
        Write-Fail "$serviceAccount is a local administrator on APP01. A service account doesn't need that."
        $failed++
    }

    if ($failed -gt 0) { throw "$failed check(s) failed. Keep investigating, then rerun Verify." }
    Write-Pass 'All checks passed. SQL Server runs as svc_sql and survives a policy refresh.'
}

switch ($Action) {
    'Reset'  { Reset-Lab }
    'Break'  { Invoke-Break $Scenario }
    'Verify' { Test-Lab }
}
