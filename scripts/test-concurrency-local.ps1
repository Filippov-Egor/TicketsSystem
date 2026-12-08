param(
    [string]$Psql = 'C:\Program Files\PostgreSQL\18\bin\psql.exe',
    [string]$DbHost = '127.0.0.1',
    [int]$Port = 5432,
    [string]$DbUser = 'postgres',
    [string]$Database = 'tickets_system_test'
)
$ErrorActionPreference = 'Stop'
if ($Database -ne 'tickets_system_test') { throw 'Run this test only in tickets_system_test.' }
if (-not (Test-Path -LiteralPath $Psql)) { throw 'psql.exe not found. Use -Psql to specify its path.' }
$tag = 'ct-' + [Guid]::NewGuid().ToString('N')
$script:sessions = @()
$secret = Read-Host 'PostgreSQL password' -AsSecureString
$ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
try { $script:password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Start-Session([string]$Name) {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $Psql
    $info.Arguments = '-X -w -q -A -t -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -h "{0}" -p {1} -U "{2}" -d "{3}"' -f $DbHost,$Port,$DbUser,$Database
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $utf8
    $info.StandardErrorEncoding = $utf8
    $info.EnvironmentVariables['PGPASSWORD'] = $script:password
    $info.EnvironmentVariables['PGCLIENTENCODING'] = 'UTF8'
    $info.EnvironmentVariables['PGAPPNAME'] = $Name
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $info
    [void]$proc.Start()
    $s = [pscustomobject]@{ Process=$proc; Out=$proc.StandardOutput.ReadToEndAsync(); Err=$proc.StandardError.ReadToEndAsync() }
    $script:sessions += $s
    return $s
}
function Send-Sql($Session,[string]$Sql) {
    $Session.Process.StandardInput.WriteLine($Sql)
    $Session.Process.StandardInput.Flush()
}
function Finish-Session($Session,[switch]$AllowFailure) {
    $Session.Process.StandardInput.Close()
    if (-not $Session.Process.WaitForExit(30000)) { $Session.Process.Kill(); throw 'psql session timed out' }
    $result = [pscustomobject]@{ Code=$Session.Process.ExitCode; Output=$Session.Out.GetAwaiter().GetResult().Trim(); Error=$Session.Err.GetAwaiter().GetResult().Trim() }
    if ($result.Code -ne 0 -and -not $AllowFailure) { throw "psql failed: $($result.Error)" }
    return $result
}
function Invoke-Sql([string]$Sql) {
    $s = Start-Session "$tag-monitor"
    Send-Sql $s $Sql
    $r = Finish-Session $s
    return $r.Output
}
function Assert-True([string]$Query,[string]$Message) {
    if ((Invoke-Sql $Query) -ne 't') { throw "Assertion failed: $Message" }
}
function Wait-Until([string]$Query,[string]$Message) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ((Invoke-Sql $Query) -eq 't') { return }
        Start-Sleep -Milliseconds 100
    } while ($timer.Elapsed.TotalSeconds -lt 15)
    throw "Timeout: $Message"
}
function Wait-Idle([string]$Name,[string]$Pattern) {
    Wait-Until "SELECT EXISTS(SELECT 1 FROM pg_stat_activity WHERE application_name='$Name' AND state='idle in transaction' AND query LIKE '%$Pattern%');" "session $Name did not reach transaction checkpoint"
}
function Wait-Blocked([string]$AName,[string]$BName) {
    Wait-Until "SELECT EXISTS(SELECT 1 FROM pg_stat_activity a CROSS JOIN pg_stat_activity b WHERE a.application_name='$AName' AND b.application_name='$BName' AND a.pid=ANY(pg_blocking_pids(b.pid)));" 'B did not wait for A'
}
$failure = $null
$fixtureStarted = $false
try {
    $fixtureStarted = $true
    $fixture = Invoke-Sql @"
BEGIN;
INSERT INTO users(email,password_hash,full_name) VALUES ('$tag-a@example.test','test','Concurrency A'),('$tag-b@example.test','test','Concurrency B');
INSERT INTO events(organizer_id,venue_id,title,start_datetime)
SELECT organizer_id,(SELECT venue_id FROM sections WHERE section_type='seated' ORDER BY section_id LIMIT 1),'$tag',now()+interval '1 day' FROM organizers ORDER BY organizer_id LIMIT 1;
INSERT INTO event_sections(event_id,section_id,price)
SELECT e.event_id,s.section_id,100 FROM events e JOIN sections s ON s.venue_id=e.venue_id WHERE e.title='$tag' AND s.section_type='seated' ORDER BY s.section_id LIMIT 1;
INSERT INTO tickets(event_id,event_section_id,seat_id,price)
SELECT es.event_id,es.event_section_id,se.seat_id,100 FROM event_sections es JOIN events e USING(event_id) JOIN seats se USING(section_id) WHERE e.title='$tag' ORDER BY se.seat_id LIMIT 3;
COMMIT;
SELECT (SELECT user_id FROM users WHERE email='$tag-a@example.test'),(SELECT user_id FROM users WHERE email='$tag-b@example.test'),string_agg(t.ticket_id::text,'|' ORDER BY t.ticket_id) FROM tickets t JOIN events e USING(event_id) WHERE e.title='$tag';
"@
    $ids = $fixture.Split('|')
    if ($ids.Count -ne 5 -or @($ids | Where-Object { $_ -notmatch '^\d+$' }).Count -ne 0) { throw "Need seed with organizer and 3 seats: $fixture" }
    $u1,$u2,$t1,$t2,$t3 = $ids | ForEach-Object { [int]$_ }
    Write-Host "Fixture: users $u1/$u2; tickets $t1/$t2/$t3"
    $an = "$tag-a1"; $bn = "$tag-b1"
    $a = Start-Session $an; $b = Start-Session $bn
    Send-Sql $a "BEGIN ISOLATION LEVEL READ COMMITTED; SELECT create_order($u1,ARRAY[$t1]);"
    Wait-Idle $an 'create_order'
    Send-Sql $b "SELECT create_order($u2,ARRAY[$t1]);"
    Wait-Blocked $an $bn
    Write-Host 'PASS: two sessions, B is blocked by A (pg_blocking_pids)'
    Send-Sql $a 'COMMIT;'
    $ar = Finish-Session $a; $br = Finish-Session $b -AllowFailure
    if ($br.Code -eq 0 -or $br.Error -notmatch 'P0001') { throw "Expected business refusal, got: $($br.Error)" }
    Assert-True "SELECT count(*)=1 AND bool_and(o.user_id=$u1 AND ot.is_active AND t.status='reserved') FROM order_tickets ot JOIN orders o USING(order_id) JOIN tickets t USING(ticket_id) WHERE t.ticket_id=$t1;" 'one successful reserve only'
    Write-Host 'PASS: COMMIT by A prevents double reservation'

    $an = "$tag-a2"; $bn = "$tag-b2"
    $a = Start-Session $an; $b = Start-Session $bn
    Send-Sql $a "BEGIN; SELECT create_order($u1,ARRAY[$t2]);"
    Wait-Idle $an 'create_order'
    Send-Sql $b "SELECT create_order($u2,ARRAY[$t2]);"
    Wait-Blocked $an $bn
    Send-Sql $a 'ROLLBACK;'
    $ar = Finish-Session $a; $br = Finish-Session $b
    Assert-True "SELECT count(*)=1 AND bool_and(o.user_id=$u2 AND ot.is_active AND t.status='reserved') FROM order_tickets ot JOIN orders o USING(order_id) JOIN tickets t USING(ticket_id) WHERE t.ticket_id=$t2;" 'B succeeds after A rollback'
    Write-Host 'PASS: ROLLBACK by A lets B reserve'

    $oid = Invoke-Sql "SELECT order_id FROM order_tickets WHERE ticket_id=$t2 AND is_active;"
    if ($oid -notmatch '^\d+$') { throw 'Missing order for expiry test' }
    # release_expired_reservations can also release other expired orders in this test DB.
    [void](Invoke-Sql "UPDATE tickets SET reserved_until=clock_timestamp()-interval '1 minute' WHERE ticket_id=$t2;")
    $an = "$tag-a3"; $bn = "$tag-b3"
    $a = Start-Session $an; $b = Start-Session $bn
    Send-Sql $a 'BEGIN; SELECT release_expired_reservations();'
    Wait-Idle $an 'release_expired_reservations'
    Send-Sql $b "SELECT pay_order($oid,'test','$tag-payment');"
    Wait-Blocked $an $bn
    Send-Sql $a 'COMMIT;'
    $ar = Finish-Session $a; $br = Finish-Session $b -AllowFailure
    if ($br.Code -eq 0 -or $br.Error -notmatch 'P0001') { throw "Expected payment refusal, got: $($br.Error)" }
    Assert-True "SELECT EXISTS(SELECT 1 FROM orders o JOIN order_tickets ot USING(order_id) JOIN tickets t USING(ticket_id) WHERE o.order_id=$oid AND o.status='cancelled' AND NOT ot.is_active AND t.status='available' AND t.reserved_until IS NULL) AND NOT EXISTS(SELECT 1 FROM payments WHERE order_id=$oid);" 'expired order cannot be paid'
    Write-Host 'PASS: concurrent release wins; payment rejected and no payment row'

    # Non-repeatable read in READ COMMITTED vs stable snapshot in REPEATABLE READ.
    foreach ($level in @('READ COMMITTED','REPEATABLE READ')) {
        $an = "$tag-isolation"; $a = Start-Session $an
        $before = [int](Invoke-Sql "SELECT version FROM tickets WHERE ticket_id=$t3;")
        Send-Sql $a "BEGIN ISOLATION LEVEL $level; SELECT version FROM tickets WHERE ticket_id=$t3;"
        Wait-Idle $an 'SELECT version'
        [void](Invoke-Sql "UPDATE tickets SET version=version+1 WHERE ticket_id=$t3;")
        Send-Sql $a "SELECT version FROM tickets WHERE ticket_id=$t3; COMMIT;"
        $ar = Finish-Session $a
        $values = @($ar.Output -split '\r?\n' | Where-Object { $_ -match '^\d+$' })
        $expected = $before; if ($level -eq 'READ COMMITTED') { $expected++ }
        if ($values.Count -ne 2 -or [int]$values[0] -ne $before -or [int]$values[1] -ne $expected) { throw "Unexpected isolation result $level : $($ar.Output)" }
        Write-Host "PASS: $level reads $before then $expected"
    }
} catch { $failure = $_ }
finally {
    foreach ($s in $script:sessions) {
        if (-not $s.Process.HasExited) { $s.Process.Kill(); [void]$s.Process.WaitForExit(5000) }
    }
    if ($fixtureStarted) {
        try {
            [void](Invoke-Sql @"
BEGIN;
DELETE FROM payments WHERE order_id IN (SELECT order_id FROM orders WHERE user_id IN (SELECT user_id FROM users WHERE email IN ('$tag-a@example.test','$tag-b@example.test')));
DELETE FROM orders WHERE user_id IN (SELECT user_id FROM users WHERE email IN ('$tag-a@example.test','$tag-b@example.test'));
DELETE FROM tickets WHERE event_id IN (SELECT event_id FROM events WHERE title='$tag');
DELETE FROM event_sections WHERE event_id IN (SELECT event_id FROM events WHERE title='$tag');
DELETE FROM events WHERE title='$tag';
DELETE FROM users WHERE email IN ('$tag-a@example.test','$tag-b@example.test');
COMMIT;
"@)
            Write-Host 'Fixture cleaned; audit history and sequence gaps remain.'
        } catch { if ($null -eq $failure) { $failure = $_ }; Write-Warning "Cleanup failed for $tag : $_" }
    }
    $script:password = $null
    $secret.Dispose()
    foreach ($s in $script:sessions) { $s.Process.Dispose() }
}
if ($null -ne $failure) { throw $failure }
Write-Host 'CONCURRENCY TEST PASSED'
