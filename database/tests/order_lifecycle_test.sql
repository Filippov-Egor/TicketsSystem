\set ON_ERROR_STOP on
-- Тест на наполненной базе после 007. Все изменения данных откатываются.
BEGIN;
DO $$
DECLARE uid integer; uid2 integer; ids integer[]; t1 integer; t2 integer; t3 integer;
        a integer; b integer; c integer; p integer; v integer; tx text := 'lifecycle-' || gen_random_uuid()::text;
        before_count bigint; before_audit bigint; rejected boolean;
        historical_before integer[]; historical_after integer[];
BEGIN
    INSERT INTO users(email,password_hash,full_name) VALUES(tx || '@example.test','test','Lifecycle A') RETURNING user_id INTO uid;
    INSERT INTO users(email,password_hash,full_name) VALUES(tx || '-b@example.test','test','Lifecycle B') RETURNING user_id INTO uid2;
    SELECT array_agg(ticket_id ORDER BY ticket_id) INTO ids FROM (
        SELECT t.ticket_id FROM tickets t WHERE t.status = 'available' AND t.price > 0
        AND NOT EXISTS (SELECT 1 FROM order_tickets ot WHERE ot.ticket_id=t.ticket_id AND ot.is_active)
        ORDER BY t.ticket_id LIMIT 3
    ) s;
    IF COALESCE(cardinality(ids),0) <> 3 THEN RAISE EXCEPTION 'Need 3 available paid tickets'; END IF;
    t1 := ids[1]; t2 := ids[2]; t3 := ids[3];
    -- У доступного билета уже может быть история отменённых заказов.
    SELECT COALESCE(array_agg(order_id ORDER BY order_id), ARRAY[]::integer[])
        INTO historical_before
    FROM order_tickets WHERE ticket_id=t1 AND NOT is_active;
    RAISE NOTICE 'Fixture ticket %: % pre-existing historical links', t1, cardinality(historical_before);
    SELECT version INTO v FROM tickets WHERE ticket_id=t1;
    a := create_order(uid,ARRAY[t1,t2]);
    IF (SELECT count(*) FROM order_tickets WHERE order_id=a AND is_active) <> 2
       OR (SELECT count(*) FROM tickets WHERE ticket_id=ANY(ARRAY[t1,t2]) AND status='reserved' AND reserved_until > clock_timestamp()) <> 2
       OR (SELECT version FROM tickets WHERE ticket_id=t1) <> v+1 THEN RAISE EXCEPTION 'Reserve failed'; END IF;
    -- Вторая попытка с активным билетом должна быть отвергнута.
    rejected := false;
    BEGIN PERFORM create_order(uid2,ARRAY[t1]);
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%недоступны%' THEN RAISE; END IF; rejected := true;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'Double reserve accepted'; END IF;
    -- Частичный уникальный индекс защищает даже от прямой вставки.
    rejected := false;
    BEGIN
        INSERT INTO orders(user_id,total_amount) VALUES(uid2,1) RETURNING order_id INTO c;
        INSERT INTO order_tickets(order_id,ticket_id) VALUES(c,t1);
    EXCEPTION WHEN unique_violation THEN rejected := true; END;
    IF NOT rejected THEN RAISE EXCEPTION 'Partial unique index failed'; END IF;
    RAISE NOTICE 'PASS: reserve and duplicate prevention';

    -- Истечение одного билета отменяет весь заказ и освобождает оба билета.
    UPDATE tickets SET reserved_until=clock_timestamp()-interval '1 minute' WHERE ticket_id=t1;
    rejected := false;
    BEGIN PERFORM pay_order(a,'test',tx || '-expired');
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%истёк%' THEN RAISE; END IF; rejected := true;
    END;
    IF NOT rejected OR EXISTS(SELECT 1 FROM payments WHERE order_id=a) THEN RAISE EXCEPTION 'Expired payment accepted'; END IF;
    PERFORM release_expired_reservations();
    IF (SELECT status FROM orders WHERE order_id=a) <> 'cancelled'
       OR (SELECT count(*) FROM order_tickets WHERE order_id=a AND NOT is_active) <> 2
       OR (SELECT count(*) FROM tickets WHERE ticket_id=ANY(ARRAY[t1,t2]) AND status='available' AND reserved_until IS NULL) <> 2
       OR (SELECT version FROM tickets WHERE ticket_id=t1) <> v+2 THEN RAISE EXCEPTION 'Release/history failed'; END IF;
    b := create_order(uid2,ARRAY[t1]);
    SELECT COALESCE(array_agg(order_id ORDER BY order_id), ARRAY[]::integer[])
        INTO historical_after
    FROM order_tickets WHERE ticket_id=t1 AND order_id NOT IN (a,b) AND NOT is_active;
    IF (SELECT count(*) FROM order_tickets WHERE ticket_id=t1) <> cardinality(historical_before)+2
       OR (SELECT count(*) FROM order_tickets WHERE ticket_id=t1 AND is_active) <> 1
       OR NOT EXISTS (SELECT 1 FROM order_tickets WHERE ticket_id=t1 AND order_id=a AND NOT is_active)
       OR NOT EXISTS (SELECT 1 FROM order_tickets WHERE ticket_id=t1 AND order_id=b AND is_active)
       OR historical_after IS DISTINCT FROM historical_before THEN
        RAISE EXCEPTION 'Rebooking/history failed: ticket %, old history %, current history %', t1, historical_before, historical_after;
    END IF;
    rejected := false;
    BEGIN PERFORM pay_order(a,'test',tx || '-old');
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%обработан%' THEN RAISE; END IF; rejected := true;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'Old cancelled order paid'; END IF;
    p := pay_order(b,'test',tx);
    IF (SELECT status FROM orders WHERE order_id=b) <> 'paid'
       OR NOT EXISTS(SELECT 1 FROM payments WHERE payment_id=p AND order_id=b AND status='succeeded')
       OR NOT EXISTS(SELECT 1 FROM tickets WHERE ticket_id=t1 AND status='sold' AND reserved_until IS NULL AND qr_code IS NOT NULL AND version=v+4) THEN RAISE EXCEPTION 'Payment failed'; END IF;
    rejected := false;
    BEGIN PERFORM create_order(uid,ARRAY[t1]);
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%недоступны%' THEN RAISE; END IF; rejected := true;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'Sold ticket reserved again'; END IF;
    RAISE NOTICE 'PASS: expired order, rebooking, history, payment and sold-ticket protection';

    -- Ошибка UNIQUE у платежа не меняет статус, срок и версию билета или заказ.
    c := create_order(uid,ARRAY[t2]);
    SELECT version INTO v FROM tickets WHERE ticket_id=t2;
    SELECT count(*) INTO before_count FROM payments;
    SELECT count(*) INTO before_audit FROM audit_log;
    rejected := false;
    BEGIN PERFORM pay_order(c,'test',tx);
    EXCEPTION WHEN unique_violation THEN rejected := true; END;
    IF NOT rejected OR (SELECT count(*) FROM payments) <> before_count
       OR (SELECT count(*) FROM audit_log) <> before_audit
       OR (SELECT status FROM orders WHERE order_id=c) <> 'created'
       OR NOT EXISTS(SELECT 1 FROM tickets WHERE ticket_id=t2 AND status='reserved' AND version=v AND reserved_until IS NOT NULL) THEN RAISE EXCEPTION 'Failed payment changed data'; END IF;
    -- Автоматическое освобождение при новой попытке после истечения.
    UPDATE tickets SET reserved_until=clock_timestamp()-interval '1 minute' WHERE ticket_id=t2;
    a := create_order(uid2,ARRAY[t2]);
    IF (SELECT status FROM orders WHERE order_id=c) <> 'cancelled'
       OR NOT EXISTS(SELECT 1 FROM order_tickets WHERE order_id=a AND ticket_id=t2 AND is_active) THEN RAISE EXCEPTION 'Automatic expiry failed'; END IF;
    -- Некорректный массив: дубликат, NULL, недоступный билет в наборе.
    SELECT count(*) INTO before_count FROM orders;
    rejected := false;
    BEGIN PERFORM create_order(uid,ARRAY[t3,t3]); EXCEPTION WHEN raise_exception THEN rejected := true; END;
    IF NOT rejected THEN RAISE EXCEPTION 'Duplicate input accepted'; END IF;
    rejected := false;
    BEGIN PERFORM create_order(uid,ARRAY[t3,NULL::integer]); EXCEPTION WHEN raise_exception THEN rejected := true; END;
    IF NOT rejected THEN RAISE EXCEPTION 'NULL input accepted'; END IF;
    rejected := false;
    BEGIN PERFORM create_order(uid,ARRAY[t3,t1]); EXCEPTION WHEN raise_exception THEN rejected := true; END;
    IF NOT rejected OR (SELECT count(*) FROM orders) <> before_count
       OR (SELECT status FROM tickets WHERE ticket_id=t3) <> 'available' THEN RAISE EXCEPTION 'Partial reservation accepted'; END IF;
    RAISE NOTICE 'PASS: payment failure and invalid/mixed ticket arrays';

    IF NOT EXISTS(SELECT 1 FROM audit_log WHERE table_name='orders' AND record_id=b::text AND operation='UPDATE' AND new_data->>'status'='paid')
       OR NOT EXISTS(SELECT 1 FROM audit_log WHERE table_name='payments' AND record_id=p::text AND operation='INSERT')
       OR EXISTS(SELECT 1 FROM audit_log WHERE table_name='users' AND (old_data ? 'password_hash' OR new_data ? 'password_hash')) THEN RAISE EXCEPTION 'Audit validation failed'; END IF;
    RAISE NOTICE 'PASS: audit IDs and password hash redaction';
END $$;
ROLLBACK;
\echo ORDER LIFECYCLE TEST PASSED
