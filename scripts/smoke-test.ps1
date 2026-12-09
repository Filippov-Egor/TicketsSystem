$ErrorActionPreference = 'Stop'
$baseUrl = if ($env:TICKETS_URL) { $env:TICKETS_URL.TrimEnd('/') } else { 'http://localhost:8080' }
$suffix = [Guid]::NewGuid().ToString('N').Substring(0, 10)
$password = 'Sm0ke!' + [Guid]::NewGuid().ToString('N')

function Post-Json([string]$Url, $Body, $Headers = @{}) {
  Invoke-RestMethod $Url -Method Post -Headers $Headers -ContentType 'application/json' -Body ($Body | ConvertTo-Json -Depth 5)
}

$buyerEmail = "buyer.$suffix@example.test"
Post-Json "$baseUrl/api/auth/register" @{
  email = $buyerEmail; password = $password; fullName = 'Smoke Buyer'; role = 'buyer'
} | Out-Null
$buyer = Post-Json "$baseUrl/api/auth/login" @{ email = $buyerEmail; password = $password }
$buyerHeaders = @{ Authorization = "Bearer $($buyer.token)" }

$catalog = Invoke-RestMethod "$baseUrl/api/events?page=1&pageSize=1"
if ($catalog.total -lt 1) { throw 'Catalog is empty.' }
$event = Invoke-RestMethod "$baseUrl/api/events/$($catalog.items[0].eventId)"
$ticketId = $event.tickets[0].ticketId
$order = Post-Json "$baseUrl/api/orders" @{ ticketIds = @($ticketId) } $buyerHeaders
$payment = Post-Json "$baseUrl/api/orders/$($order.orderId)/pay" @{
  paymentSystem = 'smoke'; transactionId = "smoke-$suffix"
} $buyerHeaders
$orders = Invoke-RestMethod "$baseUrl/api/orders/my" -Headers $buyerHeaders
if ($orders[0].status -ne 'paid') { throw 'Paid order was not returned.' }

$organizerEmail = "organizer.$suffix@example.test"
Post-Json "$baseUrl/api/auth/register" @{
  email = $organizerEmail; password = $password; fullName = 'Smoke Organizer';
  role = 'organizer'; companyName = 'Smoke Events'
} | Out-Null
$organizer = Post-Json "$baseUrl/api/auth/login" @{ email = $organizerEmail; password = $password }
$organizerHeaders = @{ Authorization = "Bearer $($organizer.token)" }
$venues = Invoke-RestMethod "$baseUrl/api/venues"
$draft = Post-Json "$baseUrl/api/events" @{
  venueId = $venues[0].venue_id; title = "Smoke Event $suffix"; description = 'Automated CRUD check';
  startDatetime = (Get-Date).ToUniversalTime().AddDays(60).ToString('o'); endDatetime = $null;
  ageRating = '12+'; categoryIds = @()
} $organizerHeaders
if (-not $draft.eventId) { throw 'Organizer event was not created.' }
$publication = Post-Json "$baseUrl/api/events/$($draft.eventId)/publish?price=1250" @{} $organizerHeaders
if ($publication.tickets -lt 1) { throw 'Publication did not issue tickets.' }
$published = Invoke-RestMethod "$baseUrl/api/events/$($draft.eventId)"
if ($published.tickets.Count -ne $publication.tickets -or $published.tickets[0].price -ne 1250) {
  throw 'Published inventory does not match the organizer price.'
}

[pscustomobject]@{
  Health = (Invoke-RestMethod "$baseUrl/health").status
  BuyerOrder = $order.orderId
  Payment = $payment.paymentId
  PublishedEvent = $draft.eventId
  IssuedTickets = $publication.tickets
} | Format-List
