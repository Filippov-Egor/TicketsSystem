-- Отдельный масштабируемый набор до 100 000 строк для EXPLAIN; основную демонстрационную БД не изменяет.
CREATE TEMP TABLE load_tickets AS
SELECT g AS ticket_id,(g%1000)+1 AS event_id,(random()*5000)::numeric(10,2) price,
       CASE WHEN g%4=0 THEN 'sold' ELSE 'available' END AS status
FROM generate_series(1,100000) g;
CREATE INDEX ON load_tickets(event_id,status,price);
ANALYZE load_tickets;
EXPLAIN (ANALYZE,BUFFERS)
SELECT event_id,COUNT(*),MIN(price) FROM load_tickets WHERE status='available' GROUP BY event_id;
