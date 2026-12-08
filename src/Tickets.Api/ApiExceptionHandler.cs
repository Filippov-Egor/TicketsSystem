using Microsoft.AspNetCore.Diagnostics;
using Microsoft.AspNetCore.Mvc;
using Npgsql;

namespace Tickets.Api;

public sealed class ApiExceptionHandler(ILogger<ApiExceptionHandler> logger) : IExceptionHandler
{
    public async ValueTask<bool> TryHandleAsync(HttpContext context, Exception exception, CancellationToken ct)
    {
        var (status, title, detail) = exception switch
        {
            PostgresException { SqlState: "23505" } => (409, "Конфликт данных", "Такая запись уже существует."),
            PostgresException { SqlState: "23503" } => (409, "Запись используется", "Связанную запись нельзя удалить или изменить."),
            PostgresException { SqlState: "23502" or "23514" or "22001" or "22003" } =>
                (400, "Недопустимые данные", "Проверьте обязательные поля, длину и диапазоны значений."),
            PostgresException { SqlState: "40001" or "40P01" } =>
                (409, "Конфликт транзакций", "Повторите операцию."),
            PostgresException { SqlState: "P0001" } pg => (409, "Операция отклонена", pg.MessageText),
            UnauthorizedAccessException => (401, "Требуется авторизация", "Войдите в систему."),
            _ => (500, "Ошибка сервера", "Не удалось выполнить запрос.")
        };
        if (status == 500) logger.LogError(exception, "Unhandled request error");
        var problem = new ProblemDetails { Status = status, Title = title, Detail = detail };
        context.Response.StatusCode = status;
        await context.Response.WriteAsJsonAsync(problem, ct);
        return true;
    }
}
