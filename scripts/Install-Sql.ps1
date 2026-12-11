#Requires -Version 5.1

# Runs on APP01 through Azure Run Command as CORP\Administrator. Downloads SQL Server Express
# from Microsoft, installs the SQLEXPRESS instance running as CORP\svc_sql, and doesn't report
# success until SQL Server is running and answers a query. Each stage retries on its own, and
# the whole script is safe to run again: `terraform apply` reruns it if it fails.

param(
    [Parameter(Mandatory)]
    [string]$ServicePassword
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$serviceName = 'MSSQL$SQLEXPRESS'
$serviceAccount = 'CORP\svc_sql'
$media = 'C:\SQLMedia'
$log = 'C:\SQLMedia-install.log'

function Write-Log([string]$Message) {
    $line = '{0:u}  {1}' -f (Get-Date), $Message
    Write-Output $line
    Add-Content -Path $log -Value $line
}

function Invoke-WithRetry([string]$Name, [scriptblock]$Script, [int]$Attempts = 3, [int]$DelaySeconds = 60) {
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            Write-Log "$Name (attempt $attempt of $Attempts)"
            return & $Script
        } catch {
            Write-Log "$Name failed: $($_.Exception.Message)"
            if ($attempt -eq $Attempts) { throw "$Name failed after $Attempts attempts: $($_.Exception.Message)" }
            Start-Sleep -Seconds $DelaySeconds
        }
    }
}

function Test-SqlReady {
    $service = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
    if (-not $service) { return $false }
    if ($service.StartName -ne $serviceAccount) { throw "SQL Server runs as $($service.StartName), not $serviceAccount." }
    if ($service.State -ne 'Running') { Start-Service -Name $serviceName; Start-Sleep -Seconds 15 }

    $connection = New-Object System.Data.SqlClient.SqlConnection 'Server=.\SQLEXPRESS;Integrated Security=True;Connect Timeout=30'
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        $command.CommandText = 'SELECT SERVERPROPERTY(''ProductVersion'')'
        Write-Log "SQL Server answered a query. Version $($command.ExecuteScalar())."
    } finally {
        $connection.Dispose()
    }
    $true
}

# Already installed? Make sure it's healthy and stop there.
if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
    Invoke-WithRetry 'Check the existing SQL Server instance' { if (-not (Test-SqlReady)) { throw 'Not ready.' } } -DelaySeconds 30
    Write-Log 'SQL Server Express is already installed and running.'
    return
}

# 1. Make sure APP01 can reach the internet (through its public IP) before downloading.
Invoke-WithRetry 'Check outbound internet access' {
    if (-not (Test-NetConnection -ComputerName 'go.microsoft.com' -Port 443 -InformationLevel Quiet)) {
        throw 'Cannot reach go.microsoft.com on port 443.'
    }
} -Attempts 10 -DelaySeconds 30

# 2. Make sure the service account exists in the domain.
Invoke-WithRetry "Look up $serviceAccount" {
    $searcher = [adsisearcher]'(sAMAccountName=svc_sql)'
    if (-not $searcher.FindOne()) { throw "$serviceAccount isn't in Active Directory yet." }
} -Attempts 10 -DelaySeconds 30

# 3. Download Microsoft's SQL Server Express installer and check its signature.
New-Item -ItemType Directory -Path $media -Force | Out-Null
$bootstrapper = Join-Path $media 'SQLExpress-SSEI.exe'
Invoke-WithRetry 'Download the SQL Server Express installer' {
    Remove-Item $bootstrapper -Force -ErrorAction SilentlyContinue
    Invoke-WebRequest -Uri 'https://go.microsoft.com/fwlink/p/?linkid=2216019' -OutFile $bootstrapper -UseBasicParsing
    $signature = Get-AuthenticodeSignature -FilePath $bootstrapper
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw "The installer isn't validly signed by Microsoft (status $($signature.Status))."
    }
}

# 4. Download the installation package and extract it.
$extracted = Join-Path $media 'Setup'
Invoke-WithRetry 'Download and extract the installation package' {
    Get-ChildItem $media -Filter 'SQLEXPR*.exe' | Remove-Item -Force
    Remove-Item $extracted -Recurse -Force -ErrorAction SilentlyContinue
    $download = Start-Process -FilePath $bootstrapper -Wait -PassThru `
        -ArgumentList '/ACTION=Download', "/MEDIAPATH=$media", '/MEDIATYPE=Core', '/QUIET'
    $package = Get-ChildItem -Path $media -Filter 'SQLEXPR*.exe' | Select-Object -First 1
    if (-not $package) { throw "The package didn't download (exit code $($download.ExitCode))." }
    Start-Process -FilePath $package.FullName -Wait -ArgumentList '/q', "/x:$extracted" | Out-Null
    if (-not (Test-Path (Join-Path $extracted 'setup.exe'))) { throw "The package didn't extract setup.exe." }
}

# 5. Install. Exit code 3010 means success with a restart pending.
$setupArguments = @(
    '/Q'
    '/ACTION=Install'
    '/FEATURES=SQLEngine'
    '/INSTANCENAME=SQLEXPRESS'
    "/SQLSVCACCOUNT=""$serviceAccount"""
    "/SQLSVCPASSWORD=""$ServicePassword"""
    '/SQLSVCSTARTUPTYPE=Automatic'
    '/SQLSYSADMINACCOUNTS="CORP\Administrator"'
    '/UPDATEENABLED=False'
    '/IACCEPTSQLSERVERLICENSETERMS'
)
$script:restartNeeded = $false
Invoke-WithRetry 'Install SQL Server Express' {
    if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
        Write-Log 'The instance exists after an earlier attempt, so setup is not run again.'
        return
    }
    $setup = Start-Process -FilePath (Join-Path $extracted 'setup.exe') -ArgumentList $setupArguments -Wait -PassThru
    if ($setup.ExitCode -eq 3010) { $script:restartNeeded = $true; return }
    if ($setup.ExitCode -ne 0) {
        $summary = Get-ChildItem 'C:\Program Files\Microsoft SQL Server' -Recurse -Filter 'Summary.txt' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($summary) { Get-Content $summary.FullName -TotalCount 40 | ForEach-Object { Write-Log $_ } }
        throw "Setup exited with code $($setup.ExitCode)."
    }
} -Attempts 2 -DelaySeconds 120

# 6. Prove it works: running as svc_sql and answering a query.
Invoke-WithRetry 'Check that SQL Server is running and answers a query' {
    if (-not (Test-SqlReady)) { throw "$serviceName isn't installed." }
} -Attempts 5 -DelaySeconds 30

Remove-Item -Path $media -Recurse -Force -ErrorAction SilentlyContinue
Write-Log 'SQL Server Express (SQLEXPRESS) is installed and running as CORP\svc_sql.'

if ($script:restartNeeded) {
    Write-Log 'Setup asked for a restart. APP01 restarts in 60 seconds.'
    shutdown.exe /r /t 60 /c 'Restart requested by SQL Server setup.' | Out-Null
}
