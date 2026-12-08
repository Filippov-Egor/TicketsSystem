using System.IdentityModel.Tokens.Jwt;
using System.Security.Claims;
using System.Text;
using Dapper;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.Authorization;
using Microsoft.IdentityModel.Tokens;
using Microsoft.OpenApi.Models;
using Npgsql;
using Tickets.Api;

DefaultTypeMap.MatchNamesWithUnderscores = true;

var builder = WebApplication.CreateBuilder(args);
var connectionString = builder.Configuration.GetConnectionString("Postgres")
    ?? throw new InvalidOperationException("ConnectionStrings__Postgres is not configured.");
var jwtKey = builder.Configuration["Jwt:Key"]
    ?? throw new InvalidOperationException("Jwt__Key is not configured.");
if (jwtKey.Length < 32)
    throw new InvalidOperationException("Jwt__Key must contain at least 32 characters.");

var dataSource = new NpgsqlDataSourceBuilder(connectionString).Build();
builder.Services.AddSingleton(dataSource);
builder.Services.AddProblemDetails();
builder.Services.AddExceptionHandler<ApiExceptionHandler>();
builder.Services.AddAuthentication(JwtBearerDefaults.AuthenticationScheme)
    .AddJwtBearer(options =>
    {
        options.TokenValidationParameters = new TokenValidationParameters
        {
            ValidateIssuer = true,
            ValidateAudience = true,
            ValidateLifetime = true,
            ValidateIssuerSigningKey = true,
            ValidIssuer = builder.Configuration["Jwt:Issuer"] ?? "tickets-api",
            ValidAudience = builder.Configuration["Jwt:Audience"] ?? "tickets-web",
            IssuerSigningKey = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(jwtKey)),
            ClockSkew = TimeSpan.FromMinutes(1)
        };
    });
builder.Services.AddAuthorization();
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen(options =>
{
    options.SwaggerDoc("v1", new OpenApiInfo { Title = "Tickets API", Version = "v1" });
    options.AddSecurityDefinition("Bearer", new OpenApiSecurityScheme
    {
        Name = "Authorization",
        Type = SecuritySchemeType.Http,
        Scheme = "bearer",
        BearerFormat = "JWT",
        In = ParameterLocation.Header
    });
    options.AddSecurityRequirement(new OpenApiSecurityRequirement
    {
        [new OpenApiSecurityScheme
        {
            Reference = new OpenApiReference { Type = ReferenceType.SecurityScheme, Id = "Bearer" }
        }] = Array.Empty<string>()
    });
});

var app = builder.Build();
app.UseExceptionHandler();
app.UseSwagger();
app.UseSwaggerUI();
app.Use(async (context, next) =>
{
    context.Response.Headers.ContentSecurityPolicy = "default-src 'self'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'";
    await next();
});
app.UseDefaultFiles();
app.UseStaticFiles();
app.UseAuthentication();
app.UseAuthorization();

var auth = app.MapGroup("/api/auth").WithTags("Authentication");

auth.MapPost("/register", async (RegisterRequest request, NpgsqlDataSource db, CancellationToken ct) =>
{
    var email = request.Email.Trim().ToLowerInvariant();
    var role = request.Role.Trim().ToLowerInvariant();
    if (string.IsNullOrWhiteSpace(email) || !email.Contains('@'))
        return Results.ValidationProblem(new Dictionary<string, string[]> { ["email"] = ["Укажите корректный email."] });
    if (request.Password.Length < 8)
        return Results.ValidationProblem(new Dictionary<string, string[]> { ["password"] = ["Пароль должен содержать минимум 8 символов."] });
    if (string.IsNullOrWhiteSpace(request.FullName))
        return Results.ValidationProblem(new Dictionary<string, string[]> { ["fullName"] = ["Укажите имя."] });
    if (role is not ("buyer" or "organizer"))
        return Results.ValidationProblem(new Dictionary<string, string[]> { ["role"] = ["Допустимы роли buyer и organizer."] });
    if (role == "organizer" && string.IsNullOrWhiteSpace(request.CompanyName))
        return Results.ValidationProblem(new Dictionary<string, string[]> { ["companyName"] = ["Для организатора укажите компанию."] });

    await using var connection = await db.OpenConnectionAsync(ct);
    await using var tx = await connection.BeginTransactionAsync(ct);
    var userId = await connection.ExecuteScalarAsync<int>(new CommandDefinition("""
        INSERT INTO users(email, password_hash, full_name, phone, role)
        VALUES (@Email, @PasswordHash, @FullName, @Phone, @Role)
        RETURNING user_id;
        """, new
        {
            Email = email,
            PasswordHash = BCrypt.Net.BCrypt.HashPassword(request.Password),
            FullName = request.FullName.Trim(),
            request.Phone,
            Role = role
        }, tx, cancellationToken: ct));
    if (role == "organizer")
    {
        await connection.ExecuteAsync(new CommandDefinition("""
            INSERT INTO organizers(user_id, company_name, contact_person)
            VALUES (@UserId, @CompanyName, @ContactPerson);
            """, new { UserId = userId, CompanyName = request.CompanyName!.Trim(), ContactPerson = request.FullName.Trim() }, tx, cancellationToken: ct));
    }
    await tx.CommitAsync(ct);
    return Results.Created($"/api/users/{userId}", new { userId, email, role });
});

auth.MapPost("/login", async (LoginRequest request, NpgsqlDataSource db, IConfiguration config, CancellationToken ct) =>
{
    await using var connection = await db.OpenConnectionAsync(ct);
    var user = await connection.QuerySingleOrDefaultAsync<dynamic>(new CommandDefinition("""
        SELECT user_id, email, password_hash, full_name, role
        FROM users
        WHERE email = @Email AND is_active = TRUE;
        """, new { Email = request.Email.Trim().ToLowerInvariant() }, cancellationToken: ct));
    if (user is null || !BCrypt.Net.BCrypt.Verify(request.Password, (string)user.password_hash))
        return Results.Unauthorized();

    var claims = new[]
    {
        new Claim(JwtRegisteredClaimNames.Sub, ((int)user.user_id).ToString()),
        new Claim(JwtRegisteredClaimNames.Email, (string)user.email),
        new Claim(ClaimTypes.Name, (string)user.full_name),
        new Claim(ClaimTypes.Role, (string)user.role)
    };
    var key = new SymmetricSecurityKey(Encoding.UTF8.GetBytes(config["Jwt:Key"]!));
    var token = new JwtSecurityToken(
        config["Jwt:Issuer"] ?? "tickets-api",
        config["Jwt:Audience"] ?? "tickets-web",
        claims,
        expires: DateTime.UtcNow.AddHours(8),
        signingCredentials: new SigningCredentials(key, SecurityAlgorithms.HmacSha256));
    return Results.Ok(new
    {
        token = new JwtSecurityTokenHandler().WriteToken(token),
        user = new { id = (int)user.user_id, name = (string)user.full_name, role = (string)user.role }
    });
});

var events = app.MapGroup("/api/events").WithTags("Events");

events.MapGet("/", async (string? search, string? city, int? categoryId, DateTimeOffset? from, string? sort,
    int page, int pageSize, NpgsqlDataSource db, CancellationToken ct) =>
{
    page = Math.Max(page, 1);
    pageSize = Math.Clamp(pageSize == 0 ? 12 : pageSize, 1, 50);
    await using var connection = await db.OpenConnectionAsync(ct);
    var rows = await connection.QueryAsync<EventSummary>(new CommandDefinition("""
        SELECT e.event_id, e.title, e.description, e.start_datetime, e.end_datetime, e.status,
               e.age_rating, v.name AS venue_name, v.city,
               MIN(t.price) FILTER (WHERE t.status = 'available') AS min_price,
               COUNT(t.ticket_id) FILTER (WHERE t.status = 'available') AS available_tickets,
               COUNT(*) OVER() AS total_count
        FROM events e
        JOIN venues v ON v.venue_id = e.venue_id
        LEFT JOIN tickets t ON t.event_id = e.event_id
        WHERE e.status = 'published'
          AND (@Search IS NULL OR e.title ILIKE '%' || @Search || '%' OR e.description ILIKE '%' || @Search || '%')
          AND (@City IS NULL OR v.city ILIKE @City)
          AND e.start_datetime >= COALESCE(@FromDate, now())
          AND (@CategoryId IS NULL OR EXISTS (
              SELECT 1 FROM event_categories ec WHERE ec.event_id = e.event_id AND ec.category_id = @CategoryId))
        GROUP BY e.event_id, v.venue_id
        ORDER BY CASE WHEN @Sort = 'price' THEN MIN(t.price) FILTER (WHERE t.status = 'available') END NULLS LAST,
                 e.start_datetime, e.event_id
        LIMIT @PageSize OFFSET @Offset;
        """, new
        {
            Search = string.IsNullOrWhiteSpace(search) ? null : search.Trim(),
            City = string.IsNullOrWhiteSpace(city) ? null : city.Trim(),
            CategoryId = categoryId,
            FromDate = from?.ToUniversalTime(),
            Sort = sort ?? "date",
            PageSize = pageSize,
            Offset = (page - 1) * pageSize
        }, cancellationToken: ct));
    var items = rows.AsList();
    return Results.Ok(new { items, page, pageSize, total = items.FirstOrDefault()?.TotalCount ?? 0 });
});

events.MapGet("/{id:int}", async (int id, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var connection = await db.OpenConnectionAsync(ct);
    using var result = await connection.QueryMultipleAsync(new CommandDefinition("""
        SELECT e.*, v.name AS venue_name, v.address, v.city, o.company_name
        FROM events e
        JOIN venues v ON v.venue_id = e.venue_id
        JOIN organizers o ON o.organizer_id = e.organizer_id
        WHERE e.event_id = @Id AND e.status = 'published';

        SELECT t.ticket_id, t.price, t.status, s.name AS section_name,
               st.row_number, st.seat_number
        FROM tickets t
        LEFT JOIN event_sections es ON es.event_section_id = t.event_section_id
        LEFT JOIN sections s ON s.section_id = es.section_id
        LEFT JOIN seats st ON st.seat_id = t.seat_id
        WHERE t.event_id = @Id AND t.status = 'available'
        ORDER BY s.name, st.row_number, st.seat_number
        LIMIT 300;

        SELECT c.category_id, c.name
        FROM categories c
        JOIN event_categories ec ON ec.category_id = c.category_id
        WHERE ec.event_id = @Id;
        """, new { Id = id }, cancellationToken: ct));
    var item = await result.ReadSingleOrDefaultAsync<dynamic>();
    if (item is null) return Results.NotFound();
    var tickets = (await result.ReadAsync<TicketItem>()).AsList();
    var categories = (await result.ReadAsync<dynamic>()).AsList();
    return Results.Ok(new { item, tickets, categories });
});

events.MapPost("/", [Authorize(Roles = "organizer,admin")] async (EventRequest request, ClaimsPrincipal user,
    NpgsqlDataSource db, CancellationToken ct) =>
{
    if (string.IsNullOrWhiteSpace(request.Title) || request.StartDatetime <= DateTimeOffset.UtcNow)
        return Results.BadRequest(new { message = "Нужно указать название и будущую дату начала." });
    await using var connection = await db.OpenConnectionAsync(ct);
    await using var tx = await connection.BeginTransactionAsync(ct);
    var organizerId = await connection.ExecuteScalarAsync<int?>(new CommandDefinition(
        "SELECT organizer_id FROM organizers WHERE user_id = @UserId", new { UserId = UserId(user) }, tx, cancellationToken: ct));
    if (organizerId is null) return Results.Forbid();
    var eventId = await connection.ExecuteScalarAsync<int>(new CommandDefinition("""
        INSERT INTO events(organizer_id, venue_id, title, description, start_datetime, end_datetime, age_rating)
        VALUES (@OrganizerId, @VenueId, @Title, @Description, @StartDatetime, @EndDatetime, @AgeRating)
        RETURNING event_id;
        """, new { OrganizerId = organizerId, request.VenueId, Title = request.Title.Trim(), request.Description,
            request.StartDatetime, request.EndDatetime, request.AgeRating }, tx, cancellationToken: ct));
    if (request.CategoryIds is { Length: > 0 })
    {
        await connection.ExecuteAsync(new CommandDefinition("""
            INSERT INTO event_categories(event_id, category_id)
            SELECT @EventId, unnest(@CategoryIds::int[])
            ON CONFLICT DO NOTHING;
            """, new { EventId = eventId, request.CategoryIds }, tx, cancellationToken: ct));
    }
    await tx.CommitAsync(ct);
    return Results.Created($"/api/events/{eventId}", new { eventId, status = "draft" });
});

events.MapPut("/{id:int}", [Authorize(Roles = "organizer,admin")] async (int id, EventRequest request,
    ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var connection = await db.OpenConnectionAsync(ct);
    var affected = await connection.ExecuteAsync(new CommandDefinition("""
        UPDATE events e SET venue_id=@VenueId, title=@Title, description=@Description,
            start_datetime=@StartDatetime, end_datetime=@EndDatetime, age_rating=@AgeRating
        WHERE e.event_id=@Id AND e.status='draft'
          AND (EXISTS (SELECT 1 FROM organizers o WHERE o.organizer_id=e.organizer_id AND o.user_id=@UserId)
               OR @IsAdmin);
        """, new { Id = id, request.VenueId, request.Title, request.Description, request.StartDatetime,
            request.EndDatetime, request.AgeRating, UserId = UserId(user), IsAdmin = user.IsInRole("admin") }, cancellationToken: ct));
    return affected == 0 ? Results.NotFound() : Results.NoContent();
});

events.MapPatch("/{id:int}/status", [Authorize(Roles = "organizer,admin")] async (int id, EventStatusRequest request,
    ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct) =>
{
    if (request.Status is not ("draft" or "published" or "cancelled")) return Results.BadRequest();
    await using var connection = await db.OpenConnectionAsync(ct);
    var affected = await connection.ExecuteAsync(new CommandDefinition("""
        UPDATE events e SET status=@Status
        WHERE e.event_id=@Id
          AND (EXISTS (SELECT 1 FROM organizers o WHERE o.organizer_id=e.organizer_id AND o.user_id=@UserId)
               OR @IsAdmin);
        """, new { Id = id, request.Status, UserId = UserId(user), IsAdmin = user.IsInRole("admin") }, cancellationToken: ct));
    return affected == 0 ? Results.NotFound() : Results.NoContent();
});

events.MapPost("/{id:int}/publish", [Authorize(Roles = "organizer")] async (
    int id, decimal price, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct) =>
{
    if (price <= 0 || price > 99999999.99m || decimal.Round(price, 2) != price)
        return Results.BadRequest(new { message = "Укажите положительную цену с точностью до копейки." });
    await using var connection = await db.OpenConnectionAsync(ct);
    await using var tx = await connection.BeginTransactionAsync(ct);
    var changed = await connection.ExecuteAsync(new CommandDefinition("""
        UPDATE events e SET status='published'
        WHERE e.event_id=@Id AND e.status='draft' AND e.start_datetime > now()
          AND EXISTS (SELECT 1 FROM organizers o WHERE o.organizer_id=e.organizer_id AND o.user_id=@UserId)
        """, new { Id = id, UserId = UserId(user) }, tx, cancellationToken: ct));
    if (changed == 0) return Results.Conflict(new { message = "Доступен только ваш черновик с будущей датой." });
    await connection.ExecuteAsync(new CommandDefinition("""
        INSERT INTO event_sections(event_id,section_id,price)
        SELECT e.event_id,s.section_id,@Price
        FROM events e JOIN sections s USING(venue_id)
        WHERE e.event_id=@Id AND EXISTS (SELECT 1 FROM seats WHERE section_id=s.section_id)
        ON CONFLICT (event_id,section_id) DO NOTHING;
        """, new { Id = id, Price = price }, tx, cancellationToken: ct));
    var tickets = await connection.ExecuteAsync(new CommandDefinition("""
        INSERT INTO tickets(event_id,event_section_id,seat_id,price)
        SELECT es.event_id,es.event_section_id,s.seat_id,es.price
        FROM event_sections es JOIN seats s USING(section_id) WHERE es.event_id=@Id
        ON CONFLICT (event_id,seat_id) DO NOTHING;
        """, new { Id = id }, tx, cancellationToken: ct));
    if (tickets == 0) return Results.Conflict(new { message = "На площадке нет новых мест для продажи." });
    await tx.CommitAsync(ct);
    return Results.Ok(new { tickets });
});

events.MapDelete("/{id:int}", [Authorize(Roles = "organizer,admin")] async (int id, ClaimsPrincipal user,
    NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var connection = await db.OpenConnectionAsync(ct);
    var affected = await connection.ExecuteAsync(new CommandDefinition("""
        DELETE FROM events e WHERE e.event_id=@Id AND e.status='draft'
          AND (EXISTS (SELECT 1 FROM organizers o WHERE o.organizer_id=e.organizer_id AND o.user_id=@UserId)
               OR @IsAdmin);
        """, new { Id = id, UserId = UserId(user), IsAdmin = user.IsInRole("admin") }, cancellationToken: ct));
    return affected == 0 ? Results.NotFound() : Results.NoContent();
});

var venues = app.MapGroup("/api/venues").WithTags("Venues");
venues.MapGet("/", async (NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    return Results.Ok(await c.QueryAsync(new CommandDefinition("SELECT * FROM venues ORDER BY city, name", cancellationToken: ct)));
});
venues.MapPost("/", [Authorize(Roles = "organizer,admin")] async (VenueRequest r, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    var id = await c.ExecuteScalarAsync<int>(new CommandDefinition("""
        INSERT INTO venues(name,address,city,capacity,description) VALUES(@Name,@Address,@City,@Capacity,@Description)
        RETURNING venue_id;
        """, r, cancellationToken: ct));
    return Results.Created($"/api/venues/{id}", new { venueId = id });
});
venues.MapPut("/{id:int}", [Authorize(Roles = "organizer,admin")] async (int id, VenueRequest r, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    var n = await c.ExecuteAsync(new CommandDefinition("""
        UPDATE venues SET name=@Name,address=@Address,city=@City,capacity=@Capacity,description=@Description WHERE venue_id=@Id
        """, new { Id = id, r.Name, r.Address, r.City, r.Capacity, r.Description }, cancellationToken: ct));
    return n == 0 ? Results.NotFound() : Results.NoContent();
});
venues.MapDelete("/{id:int}", [Authorize(Roles = "admin")] async (int id, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    var n = await c.ExecuteAsync(new CommandDefinition("DELETE FROM venues WHERE venue_id=@Id", new { Id = id }, cancellationToken: ct));
    return n == 0 ? Results.NotFound() : Results.NoContent();
});

var categories = app.MapGroup("/api/categories").WithTags("Categories");
categories.MapGet("/", async (NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    return Results.Ok(await c.QueryAsync(new CommandDefinition("SELECT * FROM categories ORDER BY name", cancellationToken: ct)));
});
categories.MapPost("/", [Authorize(Roles = "organizer,admin")] async (CategoryRequest r, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    var id = await c.ExecuteScalarAsync<int>(new CommandDefinition(
        "INSERT INTO categories(name,description) VALUES(@Name,@Description) RETURNING category_id", r, cancellationToken: ct));
    return Results.Created($"/api/categories/{id}", new { categoryId = id });
});
categories.MapPut("/{id:int}", [Authorize(Roles = "organizer,admin")] async (int id, CategoryRequest r, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    var n = await c.ExecuteAsync(new CommandDefinition("UPDATE categories SET name=@Name,description=@Description WHERE category_id=@Id",
        new { Id = id, r.Name, r.Description }, cancellationToken: ct));
    return n == 0 ? Results.NotFound() : Results.NoContent();
});
categories.MapDelete("/{id:int}", [Authorize(Roles = "admin")] async (int id, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    var n = await c.ExecuteAsync(new CommandDefinition("DELETE FROM categories WHERE category_id=@Id", new { Id = id }, cancellationToken: ct));
    return n == 0 ? Results.NotFound() : Results.NoContent();
});

var orders = app.MapGroup("/api/orders").RequireAuthorization().WithTags("Orders");
orders.MapPost("/", async (CreateOrderRequest request, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct) =>
{
    if (request.TicketIds is not { Length: > 0 } || request.TicketIds.Length > 10)
        return Results.BadRequest(new { message = "Выберите от 1 до 10 билетов." });
    await using var c = await db.OpenConnectionAsync(ct);
    var id = await c.ExecuteScalarAsync<int>(new CommandDefinition(
        "SELECT create_order(@UserId, @TicketIds)", new { UserId = UserId(user), request.TicketIds }, cancellationToken: ct));
    return Results.Created($"/api/orders/{id}", new { orderId = id, status = "created", reservationMinutes = 15 });
});
orders.MapPost("/{id:int}/pay", async (int id, PayOrderRequest request, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    var owns = await c.ExecuteScalarAsync<bool>(new CommandDefinition(
        "SELECT EXISTS(SELECT 1 FROM orders WHERE order_id=@Id AND user_id=@UserId)", new { Id = id, UserId = UserId(user) }, cancellationToken: ct));
    if (!owns) return Results.NotFound();
    var paymentId = await c.ExecuteScalarAsync<int>(new CommandDefinition(
        "SELECT pay_order(@Id, @PaymentSystem, @TransactionId)", new { Id = id, request.PaymentSystem, request.TransactionId }, cancellationToken: ct));
    return Results.Ok(new { paymentId, orderId = id, status = "paid" });
});
orders.MapGet("/my", async (ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    var rows = await c.QueryAsync(new CommandDefinition("""
        SELECT o.order_id, o.total_amount, o.status, o.created_at,
               COUNT(ot.ticket_id) AS ticket_count, MIN(e.title) AS event_title
        FROM orders o
        JOIN order_tickets ot ON ot.order_id=o.order_id
        JOIN tickets t ON t.ticket_id=ot.ticket_id
        JOIN events e ON e.event_id=t.event_id
        WHERE o.user_id=@UserId
        GROUP BY o.order_id ORDER BY o.created_at DESC;
        """, new { UserId = UserId(user) }, cancellationToken: ct));
    return Results.Ok(rows);
});

app.MapPost("/api/reviews", [Authorize] async (ReviewRequest request, ClaimsPrincipal user, NpgsqlDataSource db, CancellationToken ct) =>
{
    if (request.Rating is < 1 or > 5) return Results.BadRequest(new { message = "Оценка должна быть от 1 до 5." });
    await using var c = await db.OpenConnectionAsync(ct);
    var hasTicket = await c.ExecuteScalarAsync<bool>(new CommandDefinition("""
        SELECT EXISTS(
            SELECT 1 FROM orders o JOIN order_tickets ot USING(order_id) JOIN tickets t USING(ticket_id)
            WHERE o.user_id=@UserId AND o.status='paid' AND ot.is_active AND t.event_id=@EventId);
        """, new { UserId = UserId(user), request.EventId }, cancellationToken: ct));
    if (!hasTicket) return Results.BadRequest(new { message = "Отзыв доступен только покупателям мероприятия." });
    var id = await c.ExecuteScalarAsync<int>(new CommandDefinition("""
        INSERT INTO reviews(user_id,event_id,rating,comment_text)
        VALUES(@UserId,@EventId,@Rating,@CommentText)
        ON CONFLICT(user_id,event_id) DO UPDATE SET rating=EXCLUDED.rating, comment_text=EXCLUDED.comment_text, created_at=now()
        RETURNING review_id;
        """, new { UserId = UserId(user), request.EventId, request.Rating, request.CommentText }, cancellationToken: ct));
    return Results.Ok(new { reviewId = id });
}).WithTags("Reviews");

var reports = app.MapGroup("/api/reports").RequireAuthorization(new AuthorizeAttribute { Roles = "organizer,admin" }).WithTags("Reports");
reports.MapGet("/top-events", async (NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    return Results.Ok(await c.QueryAsync(new CommandDefinition("""
        SELECT event_id,title,sold_tickets,revenue,average_rating,revenue_rank
        FROM mv_event_sales_summary ORDER BY revenue DESC LIMIT 20;
        """, cancellationToken: ct)));
});
reports.MapGet("/daily-sales", async (DateOnly? from, DateOnly? to, NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    return Results.Ok(await c.QueryAsync(new CommandDefinition("""
        SELECT p.paid_at::date AS sale_date, COUNT(*) AS payments, SUM(p.amount) AS revenue,
               SUM(SUM(p.amount)) OVER (ORDER BY p.paid_at::date) AS cumulative_revenue
        FROM payments p WHERE p.status='succeeded'
          AND (@FromDate IS NULL OR p.paid_at::date >= @FromDate)
          AND (@ToDate IS NULL OR p.paid_at::date <= @ToDate)
        GROUP BY p.paid_at::date ORDER BY sale_date;
        """, new { FromDate = from, ToDate = to }, cancellationToken: ct)));
});

app.MapGet("/health", async (NpgsqlDataSource db, CancellationToken ct) =>
{
    await using var c = await db.OpenConnectionAsync(ct);
    return await c.ExecuteScalarAsync<int>(new CommandDefinition("SELECT 1", cancellationToken: ct)) == 1
        ? Results.Ok(new { status = "healthy" }) : Results.StatusCode(503);
}).WithTags("System");

app.MapFallbackToFile("index.html");
app.Run();

static int UserId(ClaimsPrincipal user) =>
    int.Parse(user.FindFirstValue(ClaimTypes.NameIdentifier)
        ?? user.FindFirstValue(JwtRegisteredClaimNames.Sub)
        ?? throw new UnauthorizedAccessException());

public partial class Program;