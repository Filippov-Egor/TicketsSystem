namespace Tickets.Api;

public sealed record RegisterRequest(
    string Email,
    string Password,
    string FullName,
    string? Phone,
    string Role = "buyer",
    string? CompanyName = null);

public sealed record LoginRequest(string Email, string Password);

public sealed record VenueRequest(string Name, string Address, string City, int? Capacity, string? Description);

public sealed record CategoryRequest(string Name, string? Description);

public sealed record EventRequest(
    int VenueId,
    string Title,
    string? Description,
    DateTimeOffset StartDatetime,
    DateTimeOffset? EndDatetime,
    string? AgeRating,
    int[]? CategoryIds);

public sealed record EventStatusRequest(string Status);

public sealed record CreateOrderRequest(int[] TicketIds);

public sealed record PayOrderRequest(string PaymentSystem, string TransactionId);

public sealed record ReviewRequest(int EventId, short Rating, string? CommentText);
