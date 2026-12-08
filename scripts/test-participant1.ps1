param(
    [string]$Psql = 'C:\Program Files\PostgreSQL\18\bin\psql.exe',
    [string]$DbHost = '127.0.0.1',
    [int]$Port = 5432,
    [string]$DbUser = 'postgres',
    [switch]$KeepCleanDatabase
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $Psql -PathType Leaf)) { throw 'psql.exe not found' }
$main = 'tickets_system_test'
$clean = 'tickets_p1_clean_' + [Guid]::NewGuid().ToString('N').Substring(0,12)
$oldPassword = $env:PGPASSWORD
$oldEncoding = $env:PGCLIENTENCODING
$secret = Read-Host 'PostgreSQL password' -AsSecureString
$ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
try { $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr); $secret.Dispose() }
$env:PGCLIENTENCODING = 'UTF8'
$baseArgs = @('-X','-w','-h',$DbHost,'-p',"$Port",'-U',$DbUser,'-v','ON_ERROR_STOP=1')
function Invoke-Psql([string]$Database, [string[]]$Arguments) {
    & $Psql @baseArgs -d $Database @Arguments
    if ($LASTEXITCODE -ne 0) { throw "psql failed (exit $LASTEXITCODE) on $Database : $($Arguments -join ' ')" }
}
function Run-Tests([string]$Database) {
    foreach ($file in @('database_tests.sql','order_lifecycle_test.sql','event_import_test.sql','integrity_test.sql')) {
        Write-Host "=== $Database : $file ==="
        Invoke-Psql $Database @('-f',"database/tests/$file")
    }
}
$created = $false
Push-Location (Split-Path -Parent $PSScriptRoot)
try {
    Write-Host '=== Regression on existing test database ==='
    Run-Tests $main
    Write-Host 'PASS: existing test database'
    Write-Host "=== Fresh installation: $clean ==="
    Invoke-Psql $main @('-c',"CREATE DATABASE $clean TEMPLATE template0 ENCODING 'UTF8';")
    $created = $true
    $files = @('001_schema.sql','002_migration_ticket_reservation.sql','003_server_logic.sql','004_seed.sql','005_analytics.sql','006_indexes.sql','007_migration_order_lifecycle.sql','008_event_import.sql')
    foreach ($file in $files) {
        Write-Host "=== init/$file ==="
        Invoke-Psql $clean @('-f',"database/init/$file")
    }
    Invoke-Psql $clean @('-c',@'
DO $$ BEGIN
 IF (SELECT count(*) FROM users) <> 60 OR (SELECT count(*) FROM tickets) <> 6000 OR (SELECT count(*) FROM orders) <> 100 THEN
  RAISE EXCEPTION 'Unexpected seed counts';
 END IF;
 IF to_regclass('public.uq_active_order_ticket') IS NULL OR to_regclass('public.event_import_errors') IS NULL THEN
  RAISE EXCEPTION 'Missing migration objects';
 END IF;
 IF (SELECT count(*) FROM order_tickets WHERE is_active) <> 100 THEN RAISE EXCEPTION 'Unexpected active links'; END IF;
 IF EXISTS (SELECT 1 FROM audit_log WHERE table_name='users' AND (old_data ? 'password_hash' OR new_data ? 'password_hash')) THEN RAISE EXCEPTION 'Audit contains hashes'; END IF;
 RAISE NOTICE 'PASS: clean seed counts, active links, import objects and audit redaction';
END $$;
'@)
    Run-Tests $clean
    Write-Host 'PASS: clean database installation and regression'
    if (-not $KeepCleanDatabase) {
        Invoke-Psql $main @('-c',"DROP DATABASE $clean;")
        $created = $false
        Write-Host 'Temporary clean database removed.'
    } else { Write-Host "Clean database retained: $clean" }
    Write-Host 'PARTICIPANT 1 INTEGRATION TEST PASSED'
} catch {
    if ($created) { Write-Warning "Temporary database retained for diagnosis: $clean" }
    throw
} finally {
    Pop-Location
    $env:PGPASSWORD = $oldPassword
    $env:PGCLIENTENCODING = $oldEncoding
}
