param([string]$Project)

$ErrorActionPreference = 'Stop'
$composeArgs = @('compose')
if ($Project) { $composeArgs += @('-p', $Project) }
foreach ($test in 'database_tests.sql', 'concurrency_test.sql', 'analytics_test.sql') {
    Get-Content -Raw (Join-Path $PSScriptRoot "../database/tests/$test") |
        docker @composeArgs exec -T postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
    if ($LASTEXITCODE -ne 0) { throw "Database test failed: $test" }
}
