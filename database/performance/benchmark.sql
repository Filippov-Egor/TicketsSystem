\timing on
CREATE TEMP TABLE benchmark_tickets AS
SELECT g AS ticket_id,(g%1000)+1 AS event_id,(500+random()*4500)::numeric(10,2) AS price,
       CASE WHEN g%4=0 THEN 'sold' ELSE 'available' END::text AS status
FROM generate_series(1,100000) g;
ANALYZE benchmark_tickets;

-- План до оптимизации.
EXPLAIN (ANALYZE,BUFFERS)
SELECT ticket_id,price FROM benchmark_tickets
WHERE event_id=778 AND status='available' ORDER BY price LIMIT 20;

CREATE INDEX benchmark_tickets_available
ON benchmark_tickets(event_id,price) WHERE status='available';
ANALYZE benchmark_tickets;

-- Тот же запрос после добавления частичного индекса.
EXPLAIN (ANALYZE,BUFFERS)
SELECT ticket_id,price FROM benchmark_tickets
WHERE event_id=778 AND status='available' ORDER BY price LIMIT 20;
