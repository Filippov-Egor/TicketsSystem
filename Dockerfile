FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build
WORKDIR /src
COPY src/Tickets.Api/Tickets.Api.csproj src/Tickets.Api/
RUN dotnet restore src/Tickets.Api/Tickets.Api.csproj
COPY src/Tickets.Api/ src/Tickets.Api/
RUN dotnet publish src/Tickets.Api/Tickets.Api.csproj -c Release -o /app --no-restore

FROM mcr.microsoft.com/dotnet/aspnet:8.0
WORKDIR /app
COPY --from=build /app .
USER $APP_UID
EXPOSE 8080
ENTRYPOINT ["dotnet", "Tickets.Api.dll"]
