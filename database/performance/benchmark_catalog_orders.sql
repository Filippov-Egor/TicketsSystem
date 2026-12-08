CREATE TEMP TABLE benchmark_events AS
SELECT g AS event_id, CASE WHEN g%10=0 THEN 'published' ELSE 'draft' END AS status,
       now() + (g-50000)*interval '1 minute' AS start_datetime
FROM generate_series(1,100000) g;
CREATE TEMP TABLE benchmark_orders AS
SELECT g AS order_id, g%1000 AS user_id, now()-g*interval '1 minute' AS created_at,
       (100+g%5000)::numeric AS total_amount
FROM generate_series(1,100000) g;
ANALYZE benchmark_events;
ANALYZE benchmark_orders;

EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM benchmark_events WHERE status='published' AND start_datetime>=now()
ORDER BY start_datetime LIMIT 30;
EXPLAIN (ANALYZE, BUFFERS)
SELECT user_id,created_at,total_amount FROM benchmark_orders WHERE user_id=10
ORDER BY created_at DESC LIMIT 20;

CREATE INDEX ON benchmark_events(status,start_datetime);
CREATE INDEX ON benchmark_orders(user_id,created_at DESC);
ANALYZE benchmark_events;
ANALYZE benchmark_orders;

EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM benchmark_events WHERE status='published' AND start_datetime>=now()
ORDER BY start_datetime LIMIT 30;
EXPLAIN (ANALYZE, BUFFERS)
SELECT user_id,created_at,total_amount FROM benchmark_orders WHERE user_id=10
ORDER BY created_at DESC LIMIT 20;
