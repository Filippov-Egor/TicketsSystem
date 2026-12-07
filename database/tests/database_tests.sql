\set ON_ERROR_STOP on
BEGIN;

DO $$
DECLARE uid INTEGER; oid INTEGER; tid INTEGER; paid INTEGER;
BEGIN
  INSERT INTO users(email,password_hash,full_name) VALUES('db-test@example.test','x','DB Test') RETURNING user_id INTO uid;
  SELECT ticket_id INTO tid FROM tickets WHERE status='available' LIMIT 1;
  oid := create_order(uid,ARRAY[tid]);
  IF (SELECT status FROM tickets WHERE ticket_id=tid) <> 'reserved' THEN RAISE EXCEPTION 'reserve scenario failed'; END IF;
  paid := pay_order(oid,'test','db-test-'||gen_random_uuid());
  IF (SELECT status FROM orders WHERE order_id=oid) <> 'paid' THEN RAISE EXCEPTION 'payment scenario failed'; END IF;
  IF (SELECT status FROM tickets WHERE ticket_id=tid) <> 'sold' THEN RAISE EXCEPTION 'ticket sale failed'; END IF;
END $$;

DO $$
BEGIN
  IF (SELECT COUNT(*) FROM v_event_catalog) = 0 THEN RAISE EXCEPTION 'catalog view is empty'; END IF;
  IF (SELECT COUNT(*) FROM mv_event_sales_summary) = 0 THEN RAISE EXCEPTION 'materialized report is empty'; END IF;
  IF (SELECT COUNT(*) FROM users) < 50 THEN RAISE EXCEPTION 'seed is incomplete'; END IF;
END $$;

-- Проверка отката: запись существует только внутри транзакции и исчезает после ROLLBACK.
INSERT INTO categories(name,description) VALUES('ROLLBACK_TEST','must disappear');
ROLLBACK;

DO $$ BEGIN
  IF EXISTS(SELECT 1 FROM categories WHERE name='ROLLBACK_TEST') THEN RAISE EXCEPTION 'rollback failed'; END IF;
END $$;
