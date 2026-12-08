\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE
    event_key integer;
    buyer_key integer;
    ticket_keys integer[];
    order_key integer;
    expected_total numeric;
    transaction_key text := 'analytics-' || gen_random_uuid();
BEGIN
    INSERT INTO events(organizer_id,venue_id,title,start_datetime,status)
    SELECT organizer_id,venue_id,'Analytics fixture',now()+interval '1 day','published'
    FROM events ORDER BY event_id LIMIT 1 RETURNING event_id INTO event_key;
    INSERT INTO event_sections(event_id,section_id,price)
    SELECT event_key,s.section_id,100 FROM sections s JOIN events e USING(venue_id)
    WHERE e.event_id=event_key ORDER BY s.section_id LIMIT 1;
    WITH inserted AS (
        INSERT INTO tickets(event_id,event_section_id,seat_id,price)
        SELECT event_key,es.event_section_id,s.seat_id,100
        FROM event_sections es JOIN seats s USING(section_id)
        WHERE es.event_id=event_key ORDER BY s.seat_id LIMIT 3
        RETURNING ticket_id
    ) SELECT array_agg(ticket_id ORDER BY ticket_id) INTO ticket_keys FROM inserted;
    SELECT user_id INTO buyer_key FROM users WHERE role='buyer' ORDER BY user_id LIMIT 1;
    order_key := create_order(buyer_key,ticket_keys[1:2]);
    PERFORM pay_order(order_key,'test',transaction_key);
    INSERT INTO reviews(user_id,event_id,rating) VALUES(buyer_key,event_key,4);
    PERFORM refresh_event_sales_summary();
    IF NOT EXISTS (
        SELECT FROM mv_event_sales_summary WHERE event_id=event_key
          AND revenue=200 AND sold_tickets=2 AND average_rating=4
    ) THEN RAISE EXCEPTION 'Sales summary expected 200, 2 sold, rating 4'; END IF;
    IF NOT EXISTS (
        SELECT FROM v_event_catalog WHERE event_id=event_key AND available_tickets=1 AND min_price=100
    ) THEN RAISE EXCEPTION 'Catalog expected one ticket at 100'; END IF;
    IF NOT EXISTS (
        SELECT FROM v_user_order_history WHERE order_id=order_key AND ticket_count=2
          AND total_amount=200 AND status='paid'
    ) THEN RAISE EXCEPTION 'History expected two paid tickets at 200 total'; END IF;
END $$;
ROLLBACK;
\echo ANALYTICS TEST PASSED
