-- Выполнять на отдельном объёмном наборе (scripts/generate-load.sql).
EXPLAIN (ANALYZE,BUFFERS)
SELECT * FROM events WHERE status='published' AND start_datetime>=now() ORDER BY start_datetime LIMIT 30;

EXPLAIN (ANALYZE,BUFFERS)
SELECT event_id,COUNT(*),MIN(price) FROM tickets WHERE status='available' GROUP BY event_id;

EXPLAIN (ANALYZE,BUFFERS)
SELECT user_id,created_at,total_amount FROM orders WHERE user_id=10 ORDER BY created_at DESC LIMIT 20;
