param(
    [string]$BaseUrl = 'http://localhost:18080',
    [string]$AdminEmail,
    [securestring]$AdminPassword
)
$ErrorActionPreference = 'Stop'
$suffix = [guid]::NewGuid().ToString('N')
$password = "Test!$suffix"

function Check($Method, $Path, [int]$Expected, $Token = '', $Body = $null) {
    $args = @{ Uri = "$BaseUrl$Path"; Method = $Method; SkipHttpErrorCheck = $true }
    if ($Token) { $args.Headers = @{ Authorization = "Bearer $Token" } }
    if ($null -ne $Body) {
        $args.ContentType = 'application/json'
        $args.Body = ConvertTo-Json -InputObject $Body -Depth 5 -Compress
    }
    $response = Invoke-WebRequest @args
    if ($response.StatusCode -ne $Expected) {
        throw "$Method ${Path}: expected $Expected, received $($response.StatusCode)"
    }
    if ($response.Content -and $Expected -lt 300) {
        $content = $response.Content
        if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
        return ConvertFrom-Json -InputObject $content
    }
}

function New-Account($Name, $Role) {
    $email = "$Name.$suffix@example.test"
    Check POST /api/auth/register 201 '' @{
        email = $email; password = $password; fullName = $Name; role = $Role; companyName = $Name
    } | Out-Null
    return (Check POST /api/auth/login 200 '' @{ email = $email; password = $password }).token
}

$buyer = New-Account buyer buyer
$owner = New-Account owner organizer
$other = New-Account other organizer
Check POST /api/auth/register 400 '' @{
    email = "denied.$suffix@example.test"; password = $password; fullName = 'Denied'; role = 'admin'
} | Out-Null

$venue = @{ name = "CRUD $suffix"; address = 'Test address'; city = 'Test city'; capacity = 40 }
$category = @{ name = "CRUD $suffix"; description = 'Test category' }
Check POST /api/venues 401 '' $venue
Check POST /api/categories 403 $buyer $category
$venueId = (Check POST /api/venues 201 $owner $venue).venueId
$categoryId = (Check POST /api/categories 201 $owner $category).categoryId
$venue.capacity = 45
$category.description = 'Updated'
Check PUT "/api/venues/$venueId" 204 $owner $venue
Check PUT "/api/categories/$categoryId" 204 $owner $category
if ((Check GET /api/venues 200 | Where-Object venue_id -eq $venueId).capacity -ne 45) { throw 'Venue update missing' }
if ((Check GET /api/categories 200 | Where-Object category_id -eq $categoryId).description -ne 'Updated') { throw 'Category update missing' }
Check DELETE "/api/venues/$venueId" 403 $owner
Check DELETE "/api/categories/$categoryId" 403 $owner

$event = @{
    venueId = $venueId; title = "CRUD $suffix"; categoryIds = @($categoryId)
    startDatetime = [DateTime]::UtcNow.AddDays(30).ToString('o')
}
Check POST /api/events 403 $buyer $event
$eventId = (Check POST /api/events 201 $owner $event).eventId
Check GET "/api/events/$eventId" 404
$event.title += ' updated'
Check PUT "/api/events/$eventId" 404 $other $event
Check DELETE "/api/events/$eventId" 404 $other
Check POST "/api/events/$eventId/publish?price=100" 409 $other
Check PUT "/api/events/$eventId" 204 $owner $event
Check POST "/api/events/$eventId/publish?price=100" 409 $owner
Check DELETE "/api/events/$eventId" 204 $owner
Check DELETE "/api/events/$eventId" 404 $owner

Check GET /api/orders/my 401
Check GET /api/orders/my 200 $buyer | Out-Null
Check GET /api/reports/top-events 401
Check GET /api/reports/top-events 403 $buyer
Check GET /api/reports/top-events 200 $owner | Out-Null
Check POST /api/reviews 401 '' @{ eventId = 1; rating = 5 }
Check POST /api/reviews 400 $buyer @{ eventId = 1; rating = 5 }

if ($AdminEmail -and $AdminPassword) {
    $credentials = [pscredential]::new($AdminEmail, $AdminPassword)
    $admin = (Check POST /api/auth/login 200 '' @{
        email = $AdminEmail; password = $credentials.GetNetworkCredential().Password
    }).token
    Check GET /api/reports/top-events 200 $admin | Out-Null
    Check DELETE "/api/categories/$categoryId" 204 $admin
    Check DELETE "/api/venues/$venueId" 204 $admin
    Check DELETE "/api/categories/$categoryId" 404 $admin
    Check DELETE "/api/venues/$venueId" 404 $admin
    Write-Output 'ADMIN ACCESS TEST PASSED'
}
Write-Output 'CRUD AND ACCESS TEST PASSED'
