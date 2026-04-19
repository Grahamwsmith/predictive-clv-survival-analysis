# =============================================================================
# PostgreSQL 16 — Automated Installation & Database Setup (Windows)
# =============================================================================
# Run this script in an ELEVATED (Administrator) PowerShell session.
# It installs PostgreSQL via winget, creates the project database, and
# confirms connectivity.
#
# Usage:
#   1. Right-click PowerShell → "Run as administrator"
#   2. Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
#   3. .\scripts\setup_postgresql.ps1
# =============================================================================

param(
    [string]$DbName     = "customer_clv",
    [string]$DbUser     = "postgres",
    [int]$DbPort        = 5432
)

$ErrorActionPreference = "Stop"

Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host " PostgreSQL Setup for CLV Pipeline"       -ForegroundColor Cyan
Write-Host "========================================`n" -ForegroundColor Cyan

# -------------------------------------------------------
# Step 1: Install PostgreSQL 16 via winget (if missing)
# -------------------------------------------------------
$pgInstalled = Get-Command psql -ErrorAction SilentlyContinue
if (-not $pgInstalled) {
    Write-Host "[1/4] PostgreSQL not found. Installing via winget..." -ForegroundColor Yellow
    winget install --id PostgreSQL.PostgreSQL.16 -e --accept-source-agreements --accept-package-agreements
    
    # Add PostgreSQL bin to PATH for this session
    $pgPath = "C:\Program Files\PostgreSQL\16\bin"
    if (Test-Path $pgPath) {
        $env:PATH = "$pgPath;$env:PATH"
        Write-Host "  Added $pgPath to PATH." -ForegroundColor Green
    } else {
        Write-Host "  WARNING: Expected path $pgPath not found." -ForegroundColor Red
        Write-Host "  You may need to locate your PostgreSQL bin directory and add it to PATH manually." -ForegroundColor Red
        Write-Host "  Then re-run this script." -ForegroundColor Red
        exit 1
    }
} else {
    Write-Host "[1/4] PostgreSQL already installed: $(psql --version)" -ForegroundColor Green
}

# -------------------------------------------------------
# Step 2: Verify the PostgreSQL service is running
# -------------------------------------------------------
Write-Host "[2/4] Checking PostgreSQL service status..." -ForegroundColor Yellow
$pgService = Get-Service -Name "postgresql*" -ErrorAction SilentlyContinue
if ($pgService) {
    if ($pgService.Status -ne "Running") {
        Write-Host "  Starting PostgreSQL service..." -ForegroundColor Yellow
        Start-Service $pgService.Name
        Start-Sleep -Seconds 3
    }
    Write-Host "  Service '$($pgService.Name)' is running." -ForegroundColor Green
} else {
    Write-Host "  WARNING: No PostgreSQL service found. It may need to be started manually." -ForegroundColor Red
    Write-Host "  Try: pg_ctl start -D 'C:\Program Files\PostgreSQL\16\data'" -ForegroundColor Yellow
}

# -------------------------------------------------------
# Step 3: Create the project database (idempotent)
# -------------------------------------------------------
Write-Host "[3/4] Creating database '$DbName' (if it doesn't exist)..." -ForegroundColor Yellow

# Check if database exists
$dbExists = & psql -U $DbUser -p $DbPort -tAc "SELECT 1 FROM pg_database WHERE datname='$DbName'" 2>$null
if ($dbExists -eq "1") {
    Write-Host "  Database '$DbName' already exists." -ForegroundColor Green
} else {
    & psql -U $DbUser -p $DbPort -c "CREATE DATABASE $DbName;"
    Write-Host "  Database '$DbName' created." -ForegroundColor Green
}

# -------------------------------------------------------
# Step 4: Verify connectivity
# -------------------------------------------------------
Write-Host "[4/4] Verifying connectivity..." -ForegroundColor Yellow
& psql -U $DbUser -p $DbPort -d $DbName -c "SELECT version();"

Write-Host "`n========================================" -ForegroundColor Cyan
Write-Host " Setup Complete"                            -ForegroundColor Cyan
Write-Host " Connection string for Python:"             -ForegroundColor Cyan
Write-Host "   postgresql://${DbUser}:YOUR_PASSWORD@localhost:${DbPort}/${DbName}" -ForegroundColor White
Write-Host "========================================`n" -ForegroundColor Cyan
