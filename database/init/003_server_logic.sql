CREATE OR REPLACE FUNCTION validate_event_section_venue()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE event_venue INTEGER; section_venue INTEGER;
BEGIN
    SELECT venue_id INTO event_venue FROM events WHERE event_id = NEW.event_id;
    SELECT venue_id INTO section_venue FROM sections WHERE section_id = NEW.section_id;
    IF event_venue IS DISTINCT FROM section_venue THEN
        RAISE EXCEPTION 'Секция относится к другой площадке';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_event_section_venue
BEFORE INSERT OR UPDATE ON event_sections
FOR EACH ROW EXECUTE FUNCTION validate_event_section_venue();

CREATE OR REPLACE FUNCTION validate_ticket_links()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE es_event INTEGER; es_section INTEGER; seat_section INTEGER;
BEGIN
    IF NEW.event_section_id IS NULL THEN
        RAISE EXCEPTION 'Для билета должна быть указана секция мероприятия';
    END IF;
    SELECT event_id, section_id INTO es_event, es_section
    FROM event_sections WHERE event_section_id = NEW.event_section_id;
    IF es_event IS DISTINCT FROM NEW.event_id THEN
        RAISE EXCEPTION 'Билет и секция относятся к разным мероприятиям';
    END IF;
    IF NEW.seat_id IS NOT NULL THEN
        SELECT section_id INTO seat_section FROM seats WHERE seat_id = NEW.seat_id;
        IF seat_section IS DISTINCT FROM es_section THEN
            RAISE EXCEPTION 'Место не принадлежит секции билета';
        END IF;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_ticket_links
BEFORE INSERT OR UPDATE OF event_id,event_section_id,seat_id ON tickets
FOR EACH ROW EXECUTE FUNCTION validate_ticket_links();

CREATE OR REPLACE FUNCTION write_audit_log()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE row_data JSONB; key_value TEXT;
BEGIN
    IF TG_OP = 'DELETE' THEN row_data := to_jsonb(OLD); ELSE row_data := to_jsonb(NEW); END IF;
    key_value := COALESCE(row_data->>'user_id', row_data->>'event_id', row_data->>'order_id', row_data->>'payment_id');
    INSERT INTO audit_log(table_name,record_id,operation,old_data,new_data)
    VALUES(TG_TABLE_NAME,key_value,TG_OP,
           CASE WHEN TG_OP IN ('UPDATE','DELETE') THEN to_jsonb(OLD) END,
           CASE WHEN TG_OP IN ('INSERT','UPDATE') THEN to_jsonb(NEW) END);
    RETURN COALESCE(NEW,OLD);
END $$;

CREATE TRIGGER trg_users_audit AFTER INSERT OR UPDATE OR DELETE ON users FOR EACH ROW EXECUTE FUNCTION write_audit_log();
CREATE TRIGGER trg_events_audit AFTER INSERT OR UPDATE OR DELETE ON events FOR EACH ROW EXECUTE FUNCTION write_audit_log();
CREATE TRIGGER trg_orders_audit AFTER INSERT OR UPDATE OR DELETE ON orders FOR EACH ROW EXECUTE FUNCTION write_audit_log();
CREATE TRIGGER trg_payments_audit AFTER INSERT OR UPDATE OR DELETE ON payments FOR EACH ROW EXECUTE FUNCTION write_audit_log();

CREATE OR REPLACE FUNCTION create_order(p_user_id INTEGER, p_ticket_ids INTEGER[])
RETURNS INTEGER LANGUAGE plpgsql AS $$
DECLARE new_order_id INTEGER; expected_count INTEGER; actual_count INTEGER; order_total NUMERIC(12,2);
BEGIN
    IF p_ticket_ids IS NULL OR cardinality(p_ticket_ids) = 0 OR cardinality(p_ticket_ids) > 10 THEN
        RAISE EXCEPTION 'Заказ должен содержать от 1 до 10 билетов';
    END IF;
    SELECT COUNT(DISTINCT value) INTO expected_count FROM unnest(p_ticket_ids) value;

    -- Единый порядок блокировок не допускает двойной продажи и снижает риск deadlock.
    PERFORM ticket_id FROM tickets WHERE ticket_id = ANY(p_ticket_ids) ORDER BY ticket_id FOR UPDATE;
    SELECT COUNT(*), SUM(price) INTO actual_count, order_total
    FROM tickets
    WHERE ticket_id = ANY(p_ticket_ids)
      AND (status = 'available' OR (status = 'reserved' AND reserved_until < now()));
    IF actual_count <> expected_count THEN
        RAISE EXCEPTION 'Один или несколько билетов уже недоступны';
    END IF;

    INSERT INTO orders(user_id,total_amount) VALUES(p_user_id,order_total) RETURNING order_id INTO new_order_id;
    INSERT INTO order_tickets(order_id,ticket_id)
    SELECT new_order_id, value FROM (SELECT DISTINCT unnest(p_ticket_ids) AS value) q;
    UPDATE tickets SET status='reserved', reserved_until=now()+interval '15 minutes', version=version+1
    WHERE ticket_id = ANY(p_ticket_ids);
    RETURN new_order_id;
END $$;

CREATE OR REPLACE FUNCTION pay_order(p_order_id INTEGER, p_payment_system TEXT, p_transaction_id TEXT)
RETURNS INTEGER LANGUAGE plpgsql AS $$
DECLARE current_order orders%ROWTYPE; new_payment_id INTEGER; invalid_count INTEGER;
BEGIN
    SELECT * INTO current_order FROM orders WHERE order_id=p_order_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Заказ не найден'; END IF;
    IF current_order.status <> 'created' THEN RAISE EXCEPTION 'Заказ уже обработан'; END IF;

    SELECT COUNT(*) INTO invalid_count
    FROM tickets t JOIN order_tickets ot USING(ticket_id)
    WHERE ot.order_id=p_order_id AND (t.status <> 'reserved' OR t.reserved_until < now());
    IF invalid_count > 0 THEN
        RAISE EXCEPTION 'Срок резерва истёк';
    END IF;

    INSERT INTO payments(order_id,amount,payment_system,transaction_id,status,paid_at)
    VALUES(p_order_id,current_order.total_amount,p_payment_system,p_transaction_id,'succeeded',now())
    RETURNING payment_id INTO new_payment_id;
    UPDATE tickets t SET status='sold', reserved_until=NULL,
        qr_code=encode(gen_random_bytes(20),'hex'), version=version+1
    FROM order_tickets ot WHERE ot.ticket_id=t.ticket_id AND ot.order_id=p_order_id;
    UPDATE orders SET status='paid',updated_at=now() WHERE order_id=p_order_id;
    RETURN new_payment_id;
END $$;

CREATE OR REPLACE FUNCTION release_expired_reservations()
RETURNS INTEGER LANGUAGE plpgsql AS $$
DECLARE released INTEGER;
BEGIN
    WITH expired_orders AS (
        UPDATE orders o SET status='cancelled',updated_at=now()
        WHERE status='created' AND EXISTS (
            SELECT 1 FROM order_tickets ot JOIN tickets t USING(ticket_id)
            WHERE ot.order_id=o.order_id AND t.status='reserved' AND t.reserved_until < now())
        RETURNING order_id
    )
    UPDATE tickets t SET status='available',reserved_until=NULL,version=version+1
    FROM order_tickets ot JOIN expired_orders eo USING(order_id)
    WHERE t.ticket_id=ot.ticket_id AND t.status='reserved';
    GET DIAGNOSTICS released = ROW_COUNT;
    RETURN released;
END $$;
