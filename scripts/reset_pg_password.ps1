# =============================================================================
# reset_pg_password.ps1 — Reset PostgreSQL Password & Create Database
# =============================================================================
# The winget silent install set a password you never saw.
# This script:
#   1. Temporarily sets authentication to 'trust' (no password)
#   2. Restarts PostgreSQL
#   3. Sets a new password you choose
#   4. Creates the 'customer_clv' database
#   5. Reverts authentication back to 'scram-sha-256' (password required)
#   6. Restarts PostgreSQL again
#
# MUST be run in an ELEVATED (Administrator) PowerShell session.
#
# Usage:
#   .\scripts\reset_pg_password.ps1 -NewPassword "YourChosenPassword"
# =============================================================================

param(
    [Parameter(Mandatory=$true)]
    [string]$NewPassword,

    [string]$DbName = "customer_clv",
    [int]$DbPort    = 5432
)

$ErrorActionPreference = "Stop"

# Paths
$pgBin     = "C:\Program Files\PostgreSQL\16\bin"
$pgDataDir = "C:\Program Files\PostgreSQL\16\data"
$hbaFile   = "$pgDataDir\pg_hba.conf"
$hbaBackup = "$pgDataDir\pg_hba.conf.bak"
$serviceName = "postgresql-x64-16"

# Ensure pg bin is in PATH
$env:PATH = "$pgBin;$env:PATH"

Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host " PostgreSQL Password Reset"               -ForegroundColor Cyan
Write-Host "========================================`n" -ForegroundColor Cyan

# ------- Step 1: Backup and modify pg_hba.conf -------
Write-Host "[1/6] Backing up pg_hba.conf..." -ForegroundColor Yellow
Copy-Item $hbaFile $hbaBackup -Force
Write-Host "      Backup saved to: $hbaBackup" -ForegroundColor Green

Write-Host "[2/6] Temporarily setting auth method to 'trust'..." -ForegroundColor Yellow
$content = Get-Content $hbaFile -Raw
# Replace all scram-sha-256 with trust for local connections
$modified = $content -replace 'scram-sha-256', 'trust'
Set-Content -Path $hbaFile -Value $modified -NoNewline
Write-Host "      Auth method changed to 'trust'." -ForegroundColor Green

# ------- Step 2: Restart PostgreSQL -------
Write-Host "[3/6] Restarting PostgreSQL service..." -ForegroundColor Yellow
Restart-Service $serviceName
Start-Sleep -Seconds 3
$svc = Get-Service $serviceName
Write-Host "      Service status: $($svc.Status)" -ForegroundColor Green

# ------- Step 3: Set new password -------
Write-Host "[4/6] Setting new password for 'postgres' user..." -ForegroundColor Yellow
# With trust auth, no password needed to connect
$alterCmd = "ALTER USER postgres WITH PASSWORD '$NewPassword';"
& psql -U postgres -p $DbPort -c $alterCmd 2>&1
if ($LASTEXITCODE -eq 0) {
    Write-Host "      Password updated successfully." -ForegroundColor Green
} else {
    Write-Host "      ERROR: Failed to set password." -ForegroundColor Red
    # Restore backup before exiting
    Copy-Item $hbaBackup $hbaFile -Force
    Restart-Service $serviceName
    exit 1
}

# ------- Step 4: Create database -------
Write-Host "[5/6] Creating database '$DbName'..." -ForegroundColor Yellow
$dbExists = & psql -U postgres -p $DbPort -tAc "SELECT 1 FROM pg_database WHERE datname='$DbName'" 2>&1
if ($dbExists -and $dbExists.Trim() -eq "1") {
    Write-Host "      Database '$DbName' already exists." -ForegroundColor Green
} else {
    & psql -U postgres -p $DbPort -c "CREATE DATABASE $DbName;" 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host "      Database '$DbName' created." -ForegroundColor Green
    } else {
        Write-Host "      ERROR: Failed to create database." -ForegroundColor Red
    }
}

# ------- Step 5: Revert pg_hba.conf to password auth -------
Write-Host "[6/6] Reverting auth method to 'scram-sha-256'..." -ForegroundColor Yellow
Copy-Item $hbaBackup $hbaFile -Force
Restart-Service $serviceName
Start-Sleep -Seconds 3
Write-Host "      Auth reverted and service restarted." -ForegroundColor Green

# ------- Verify -------
Write-Host "`n--- Verification ---" -ForegroundColor Cyan

# Set PGPASSWORD env var so psql doesn't prompt interactively
$env:PGPASSWORD = $NewPassword
& psql -U postgres -p $DbPort -d $DbName -c "SELECT version();" 2>&1

if ($LASTEXITCODE -eq 0) {
    Write-Host "`n========================================" -ForegroundColor Green
    Write-Host " SUCCESS! PostgreSQL is ready."            -ForegroundColor Green
    Write-Host ""                                          -ForegroundColor Green
    Write-Host " Database:  $DbName"                       -ForegroundColor White
    Write-Host " User:      postgres"                      -ForegroundColor White
    Write-Host " Password:  $NewPassword"                  -ForegroundColor White
    Write-Host " Port:      $DbPort"                       -ForegroundColor White
    Write-Host ""                                          -ForegroundColor Green
    Write-Host " Next step: Load the dataset"              -ForegroundColor Green
    Write-Host "   python scripts/load_dataset.py ``"      -ForegroundColor White
    Write-Host "     --csv DataCoSupplyChainDataset.csv ``" -ForegroundColor White
    Write-Host "     --password $NewPassword"              -ForegroundColor White
    Write-Host "========================================`n" -ForegroundColor Green
} else {
    Write-Host "`nWARNING: Verification failed. Check the error above." -ForegroundColor Red
}

# Clean up env var
Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
