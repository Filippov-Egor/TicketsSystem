param(
    [ValidatePattern('^tickets_release_[a-z0-9_]+$')]
    [string]$Project = ('tickets_release_' + [guid]::NewGuid().ToString('N').Substring(0,8)),
    [int]$AppPort = 18081,
    [int]$PostgresPort = 55433
)

$ErrorActionPreference = 'Stop'
function Docker-Checked {
    & docker @args
    if ($LASTEXITCODE -ne 0) { throw "Docker command failed: $($args[0])" }
}

$variables = @{}
foreach ($key in 'APP_PORT','POSTGRES_PORT','POSTGRES_PASSWORD','JWT_KEY','TICKETS_URL') {
    $variables[$key] = [Environment]::GetEnvironmentVariable($key)
}
$env:APP_PORT = "$AppPort"
$env:POSTGRES_PORT = "$PostgresPort"
$env:POSTGRES_PASSWORD = [guid]::NewGuid().ToString('N')
$env:JWT_KEY = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
$env:TICKETS_URL = "http://localhost:$AppPort"

Push-Location (Split-Path -Parent $PSScriptRoot)
try {
    if (Docker-Checked volume ls -q --filter "label=com.docker.compose.project=$Project") {
        throw 'Use a new Compose project for the clean test.'
    }
    Write-Host "Release test project: $Project"
    Docker-Checked compose -p $Project up -d --build --wait --wait-timeout 90
    $container = "$Project-postgres-1"
    Docker-Checked cp database "${container}:/tmp"
    foreach ($file in 'database_tests.sql','concurrency_test.sql','integrity_test.sql',
                      'order_lifecycle_test.sql','event_import_test.sql','analytics_test.sql') {
        Docker-Checked exec $container sh -c 'cd /tmp && psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f "database/tests/$1"' sh $file
    }
    Docker-Checked exec $container sh -c 'createdb -U "$POSTGRES_USER" tickets_system_migration_test && cd /tmp && psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d tickets_system_migration_test -f database/tests/migration_test.sql'
    Docker-Checked exec $container sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /tmp/database/analytics/queries.sql >/dev/null'
    & "$PSScriptRoot/smoke-test.ps1"
    $email = "release-$Project@example.test"
    $password = 'Admin!' + [guid]::NewGuid().ToString('N')
    $registration = @{ email=$email; password=$password; fullName='Release Test Admin'; role='buyer' }
    Invoke-RestMethod "$env:TICKETS_URL/api/auth/register" -Method Post -ContentType application/json -Body ($registration | ConvertTo-Json) | Out-Null
    "UPDATE users SET role='admin' WHERE email='$email';" |
        docker exec -i $container sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
    if ($LASTEXITCODE -ne 0) { throw 'Test admin setup failed' }
    try {
        & "$PSScriptRoot/test-crud-access.ps1" -BaseUrl $env:TICKETS_URL -AdminEmail $email -AdminPassword (ConvertTo-SecureString $password -AsPlainText -Force)
    } finally {
        "UPDATE users SET role='buyer', is_active=false WHERE email='$email';" |
            docker exec -i $container sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
        if ($LASTEXITCODE -ne 0) { throw 'Test admin cleanup failed' }
    }
    $swagger = Invoke-RestMethod "$env:TICKETS_URL/swagger/v1/swagger.json"
    if (-not $swagger.openapi -or -not $swagger.paths) { throw 'Swagger contract missing' }
    Write-Host "RELEASE TEST PASSED. Stop the test stack with: docker compose -p $Project stop"
} finally {
    Pop-Location
    foreach ($key in $variables.Keys) {
        [Environment]::SetEnvironmentVariable($key, $variables[$key])
    }
}
