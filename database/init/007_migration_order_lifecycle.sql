-- 007: история резервов, атомарные операции и корректные ключи аудита.
-- После 001--006. При обновлении существующей БД приложение должно быть остановлено.
BEGIN;
LOCK TABLE orders, tickets, order_tickets, payments, audit_log IN ACCESS EXCLUSIVE MODE;

ALTER TABLE order_tickets ADD COLUMN IF NOT EXISTS is_active boolean NOT NULL DEFAULT true;
-- Отменённые заказы сохраняют состав, но не занимают билеты.
UPDATE order_tickets ot SET is_active = false
FROM orders o WHERE o.order_id = ot.order_id AND o.status = 'cancelled' AND ot.is_active;
ALTER TABLE order_tickets DROP CONSTRAINT IF EXISTS order_tickets_ticket_id_key;
CREATE UNIQUE INDEX IF NOT EXISTS uq_active_order_ticket ON order_tickets(ticket_id) WHERE is_active;
CREATE INDEX IF NOT EXISTS ix_order_tickets_ticket_history ON order_tickets(ticket_id);
COMMENT ON COLUMN order_tickets.is_active IS 'TRUE: текущий резерв или окончательно проданный билет; FALSE: историческая связь отменённого заказа.';

CREATE OR REPLACE FUNCTION release_expired_reservations()
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE oid integer; released integer := 0; n integer;
BEGIN
    -- Сначала блокируем заказ, затем его активные билеты по возрастанию ID.
    -- Оплата использует тот же порядок блокировок.
    FOR oid IN
        SELECT o.order_id FROM orders o
        WHERE o.status = 'created' AND EXISTS (
            SELECT 1 FROM order_tickets ot JOIN tickets t USING(ticket_id)
            WHERE ot.order_id = o.order_id AND ot.is_active
              AND t.status = 'reserved' AND t.reserved_until <= clock_timestamp()
        ) ORDER BY o.order_id FOR UPDATE OF o
    LOOP
        PERFORM t.ticket_id FROM tickets t JOIN order_tickets ot USING(ticket_id)
        WHERE ot.order_id = oid AND ot.is_active ORDER BY t.ticket_id FOR UPDATE OF t;
        -- Повторная проверка после получения блокировок.
        IF EXISTS (
            SELECT 1 FROM order_tickets ot JOIN tickets t USING(ticket_id)
            WHERE ot.order_id = oid AND ot.is_active AND t.status = 'reserved'
              AND t.reserved_until <= clock_timestamp()
        ) THEN
            UPDATE tickets t SET status = 'available', reserved_until = NULL,
                version = version + 1
            FROM order_tickets ot WHERE ot.ticket_id = t.ticket_id
                AND ot.order_id = oid AND ot.is_active AND t.status = 'reserved';
            GET DIAGNOSTICS n = ROW_COUNT;
            released := released + n;
            UPDATE order_tickets SET is_active = false WHERE order_id = oid AND is_active;
            UPDATE orders SET status = 'cancelled', updated_at = clock_timestamp() WHERE order_id = oid;
        END IF;
    END LOOP;
    RETURN released;
END $$;

CREATE OR REPLACE FUNCTION create_order(p_user_id integer, p_ticket_ids integer[])
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE new_order_id integer; expected_count integer; actual_count integer;
        order_total numeric(12,2); expiry timestamptz;
BEGIN
    IF p_ticket_ids IS NULL OR cardinality(p_ticket_ids) NOT BETWEEN 1 AND 10 THEN
        RAISE EXCEPTION 'Заказ должен содержать от 1 до 10 билетов';
    END IF;
    SELECT count(DISTINCT value) INTO expected_count FROM unnest(p_ticket_ids) AS q(value);
    IF expected_count <> cardinality(p_ticket_ids) THEN
        RAISE EXCEPTION 'Список билетов содержит NULL или повторяющиеся идентификаторы';
    END IF;
    -- Автоматически освобождаем истёкшие резервы, если запрошен такой билет.
    -- Это происходит ДО блокировки выбранных билетов (заказ -> билеты).
    IF EXISTS (SELECT 1 FROM tickets WHERE ticket_id = ANY(p_ticket_ids)
               AND status = 'reserved' AND reserved_until <= clock_timestamp()) THEN
        PERFORM release_expired_reservations();
    END IF;
    PERFORM ticket_id FROM tickets WHERE ticket_id = ANY(p_ticket_ids)
        ORDER BY ticket_id FOR UPDATE;
    SELECT count(*), sum(price) INTO actual_count, order_total
    FROM tickets WHERE ticket_id = ANY(p_ticket_ids) AND status = 'available'
        AND NOT EXISTS (SELECT 1 FROM order_tickets ot WHERE ot.ticket_id = tickets.ticket_id AND ot.is_active);
    IF actual_count <> expected_count THEN
        RAISE EXCEPTION 'Один или несколько билетов уже недоступны';
    END IF;
    expiry := clock_timestamp() + interval '15 minutes';
    INSERT INTO orders(user_id,total_amount) VALUES(p_user_id,order_total) RETURNING order_id INTO new_order_id;
    INSERT INTO order_tickets(order_id,ticket_id,is_active)
        SELECT new_order_id,value,true FROM unnest(p_ticket_ids) AS q(value);
    UPDATE tickets SET status = 'reserved', reserved_until = expiry, version = version + 1
        WHERE ticket_id = ANY(p_ticket_ids);
    RETURN new_order_id;
END $$;

CREATE OR REPLACE FUNCTION pay_order(p_order_id integer, p_payment_system text, p_transaction_id text)
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE current_order orders%ROWTYPE; new_payment_id integer; n integer; invalid_count integer;
        checked_at timestamptz;
BEGIN
    SELECT * INTO current_order FROM orders WHERE order_id = p_order_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Заказ не найден'; END IF;
    IF current_order.status <> 'created' THEN RAISE EXCEPTION 'Заказ уже обработан'; END IF;
    PERFORM t.ticket_id FROM tickets t JOIN order_tickets ot USING(ticket_id)
        WHERE ot.order_id = p_order_id AND ot.is_active ORDER BY t.ticket_id FOR UPDATE OF t;
    checked_at := clock_timestamp();
    SELECT count(*), count(*) FILTER (WHERE NOT ot.is_active OR t.status <> 'reserved'
               OR t.reserved_until IS NULL OR t.reserved_until <= checked_at)
        INTO n, invalid_count
    FROM tickets t JOIN order_tickets ot USING(ticket_id) WHERE ot.order_id = p_order_id;
    IF n = 0 THEN RAISE EXCEPTION 'Заказ не содержит билетов'; END IF;
    IF invalid_count > 0 THEN RAISE EXCEPTION 'Срок резерва истёк или билет недоступен'; END IF;
    INSERT INTO payments(order_id,amount,payment_system,transaction_id,status,paid_at)
        VALUES(p_order_id,current_order.total_amount,p_payment_system,p_transaction_id,'succeeded',checked_at)
        RETURNING payment_id INTO new_payment_id;
    UPDATE tickets t SET status = 'sold', reserved_until = NULL,
        qr_code = encode(gen_random_bytes(20),'hex'), version = version + 1
    FROM order_tickets ot WHERE ot.ticket_id = t.ticket_id AND ot.order_id = p_order_id AND ot.is_active;
    UPDATE orders SET status = 'paid', updated_at = checked_at WHERE order_id = p_order_id;
    RETURN new_payment_id;
END $$;

CREATE OR REPLACE FUNCTION write_audit_log()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE row_data jsonb; key_name text; key_value text; old_json jsonb; new_json jsonb;
BEGIN
    key_name := CASE TG_TABLE_NAME WHEN 'users' THEN 'user_id' WHEN 'events' THEN 'event_id'
        WHEN 'orders' THEN 'order_id' WHEN 'payments' THEN 'payment_id' END;
    IF key_name IS NULL THEN RAISE EXCEPTION 'Неизвестная таблица аудита: %', TG_TABLE_NAME; END IF;
    IF TG_OP <> 'INSERT' THEN old_json := to_jsonb(OLD); END IF;
    IF TG_OP <> 'DELETE' THEN new_json := to_jsonb(NEW); END IF;
    row_data := COALESCE(new_json,old_json);
    key_value := row_data ->> key_name;
    -- Хеш пароля не должен попадать в журнал изменений.
    IF TG_TABLE_NAME = 'users' THEN
        old_json := old_json - 'password_hash'; new_json := new_json - 'password_hash';
    END IF;
    INSERT INTO audit_log(table_name,record_id,operation,old_data,new_data)
        VALUES(TG_TABLE_NAME,key_value,TG_OP,old_json,new_json);
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END $$;

-- Исправляем ранее записанные идентификаторы заказов и платежей, не удаляя события аудита.
UPDATE audit_log SET record_id = COALESCE(new_data,old_data) ->>
    (CASE table_name WHEN 'orders' THEN 'order_id' WHEN 'payments' THEN 'payment_id' END)
WHERE table_name IN ('orders','payments') AND record_id IS DISTINCT FROM
    (COALESCE(new_data,old_data) ->> (CASE table_name WHEN 'orders' THEN 'order_id' WHEN 'payments' THEN 'payment_id' END));
UPDATE audit_log SET old_data = old_data - 'password_hash', new_data = new_data - 'password_hash'
WHERE table_name = 'users' AND (old_data ? 'password_hash' OR new_data ? 'password_hash');

COMMIT;
