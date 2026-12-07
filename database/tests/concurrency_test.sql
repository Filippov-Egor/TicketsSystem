\set ON_ERROR_STOP on
CREATE EXTENSION IF NOT EXISTS dblink;

INSERT INTO users(email,password_hash,full_name)
VALUES('concurrency-a@example.test','x','Concurrency A')
ON CONFLICT(email) DO UPDATE SET full_name=EXCLUDED.full_name
RETURNING user_id AS user_a \gset

INSERT INTO users(email,password_hash,full_name)
VALUES('concurrency-b@example.test','x','Concurrency B')
ON CONFLICT(email) DO UPDATE SET full_name=EXCLUDED.full_name
RETURNING user_id AS user_b \gset

SELECT ticket_id FROM tickets WHERE status='available' ORDER BY ticket_id LIMIT 1 \gset

SELECT dblink_connect('buyer_a','dbname='||current_database()||' user='||current_user);
SELECT dblink_connect('buyer_b','dbname='||current_database()||' user='||current_user);
SELECT dblink_exec('buyer_a','BEGIN');

-- Первое независимое подключение резервирует билет и пока не фиксирует транзакцию.
SELECT * FROM dblink('buyer_a',format('SELECT create_order(%s,ARRAY[%s])',:user_a,:ticket_id)) AS t(order_id integer);

-- Второе подключение начинает конкурентный запрос и ждёт строчную блокировку.
SELECT dblink_send_query('buyer_b',format('SELECT create_order(%s,ARRAY[%s])',:user_b,:ticket_id));
SELECT pg_sleep(0.2);
SELECT dblink_exec('buyer_a','COMMIT');

-- После снятия блокировки второй запрос повторно проверяет статус и отклоняется.
SELECT * FROM dblink_get_result('buyer_b',false) AS t(order_id integer);
DO $$
BEGIN
  IF dblink_error_message('buyer_b') NOT ILIKE '%недоступны%' THEN
    RAISE EXCEPTION 'Конкурентный резерв не был отклонён: %',dblink_error_message('buyer_b');
  END IF;
END $$;

SELECT dblink_disconnect('buyer_a');
SELECT dblink_disconnect('buyer_b');

UPDATE tickets SET status='available',reserved_until=NULL
WHERE ticket_id=:ticket_id AND status='reserved';
DELETE FROM orders WHERE user_id IN (:user_a,:user_b);
DELETE FROM users WHERE user_id IN (:user_a,:user_b);
