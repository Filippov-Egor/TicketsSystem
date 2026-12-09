# Производительность

## Результаты замеров от 09.12.2026

Замеры выполнены на PostgreSQL 16.16 в Docker Desktop. Для каждого сценария использована отдельная временная таблица на 100 000 строк. Время взято из `Execution Time`, буферы из верхнего узла плана (сумма локальных `hit + read`).

| Запрос | До индекса, мс | После индекса, мс | Буферы до → после |
|---|---:|---:|---:|
| 20 доступных билетов события | 4,906 | 0,092 | 768 → 24 |
| 30 ближайших опубликованных событий | 9,672 | 0,059 | 640 → 6 |
| 20 последних заказов покупателя | 6,294 | 0,060 | 640 → 23 |

Во всех трёх запросах PostgreSQL заменил `Seq Scan` и сортировку `top-N heapsort` на `Index Scan`. Время выполнения зависит от нагрузки и состояния кэша.

На демонстрационной базе в `explain.sql` использован `Seq Scan`. При агрегации по доступным билетам из 6200 строк 6099 прошли фильтр.

## Запуск

Команда для PowerShell из корня проекта при запущенном Docker Compose. Для именованного проекта добавьте `-p ИМЯ` после `docker compose`.

```powershell
foreach ($file in 'benchmark.sql', 'benchmark_catalog_orders.sql') {
    Get-Content -Raw "database/performance/$file" |
        docker compose exec -T postgres sh -c 'psql -X -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
    if ($LASTEXITCODE) { throw "Benchmark failed: $file" }
}
```

[Вывод psql](performance-results.txt)
