\set ON_ERROR_STOP on
-- Только отдельная пустая база. Не запускать на рабочей БД.
DO $$
BEGIN
    IF current_database() <> 'tickets_system_migration_test' THEN
        RAISE EXCEPTION 'Use tickets_system_migration_test';
    END IF;
    IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public') THEN
        RAISE EXCEPTION 'Migration test requires an empty database';
    END IF;
END $$;

\ir ../init/001_schema.sql

-- Старые данные: два билета (один уже зарезервирован), один заказ.
BEGIN;
INSERT INTO users(email,password_hash,full_name,role)
VALUES ('migration-organizer@example.test','test-only','Migration Organizer','organizer'),
       ('migration-buyer@example.test','test-only','Migration Buyer','buyer');
INSERT INTO organizers(user_id,company_name)
SELECT user_id,'Migration Company' FROM users WHERE role='organizer';
INSERT INTO venues(name,address,city,capacity)
VALUES ('Migration Venue','Test Address','Moscow',100);
INSERT INTO sections(venue_id,name,section_type)
SELECT venue_id,'Migration Section','seated' FROM venues;
INSERT INTO seats(section_id,row_number,seat_number)
SELECT section_id,'1',g::text FROM sections CROSS JOIN generate_series(1,2) AS g;
INSERT INTO events(organizer_id,venue_id,title,start_datetime,status)
SELECT organizer_id,venue_id,'Migration Event',CURRENT_TIMESTAMP+INTERVAL '7 days','published'
FROM organizers CROSS JOIN venues;
INSERT INTO event_sections(event_id,section_id,price)
SELECT event_id,section_id,1500 FROM events CROSS JOIN sections;
INSERT INTO tickets(event_id,event_section_id,seat_id,price,status)
SELECT es.event_id,es.event_section_id,s.seat_id,1500,
       CASE WHEN s.seat_number='1' THEN 'reserved' ELSE 'available' END
FROM event_sections es JOIN seats s USING(section_id);
INSERT INTO orders(user_id,total_amount,created_at)
SELECT user_id,1500,CURRENT_TIMESTAMP-INTERVAL '10 minutes' FROM users WHERE role='buyer';
INSERT INTO order_tickets(order_id,ticket_id)
SELECT order_id,ticket_id FROM orders CROSS JOIN tickets WHERE tickets.status='reserved';
COMMIT;

CREATE TEMP TABLE before_tickets AS SELECT to_jsonb(t) AS row_data FROM tickets t;
CREATE TEMP TABLE before_orders AS SELECT to_jsonb(o) AS row_data FROM orders o;
CREATE TEMP TABLE before_links AS SELECT * FROM order_tickets;

\ir ../init/002_migration_ticket_reservation.sql

DO $$
BEGIN
    IF (SELECT count(*) FROM tickets) <> 2 OR (SELECT count(*) FROM orders) <> 1 THEN
        RAISE EXCEPTION 'FAIL: record count changed';
    END IF;
    IF EXISTS (SELECT row_data FROM before_tickets EXCEPT SELECT to_jsonb(t)-'reserved_until'-'version' FROM tickets t)
       OR EXISTS (SELECT row_data FROM before_orders EXCEPT SELECT to_jsonb(o)-'updated_at' FROM orders o)
       OR EXISTS (SELECT * FROM before_links EXCEPT SELECT * FROM order_tickets)
       OR EXISTS (SELECT * FROM order_tickets EXCEPT SELECT * FROM before_links) THEN
        RAISE EXCEPTION 'FAIL: original data changed';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM tickets WHERE status='reserved' AND reserved_until > CURRENT_TIMESTAMP AND version=0)
       OR NOT EXISTS (SELECT 1 FROM tickets WHERE status='available' AND reserved_until IS NULL AND version=0)
       OR EXISTS (SELECT 1 FROM orders WHERE updated_at IS DISTINCT FROM created_at) THEN
        RAISE EXCEPTION 'FAIL: new columns were not initialized';
    END IF;
    BEGIN
        UPDATE tickets SET reserved_until=NULL WHERE status='reserved';
        RAISE EXCEPTION 'FAIL: invalid reservation was accepted';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
    RAISE NOTICE 'PASS: existing data preserved, legacy reservation migrated, CHECK enforced';
END $$;

CREATE TEMP TABLE after_tickets AS SELECT to_jsonb(t) AS row_data FROM tickets t;
CREATE TEMP TABLE after_orders AS SELECT to_jsonb(o) AS row_data FROM orders o;

\ir ../init/002_migration_ticket_reservation.sql

DO $$
BEGIN
    IF EXISTS (SELECT row_data FROM after_tickets EXCEPT SELECT to_jsonb(t) FROM tickets t)
       OR EXISTS (SELECT to_jsonb(t) FROM tickets t EXCEPT SELECT row_data FROM after_tickets)
       OR EXISTS (SELECT row_data FROM after_orders EXCEPT SELECT to_jsonb(o) FROM orders o)
       OR EXISTS (SELECT to_jsonb(o) FROM orders o EXCEPT SELECT row_data FROM after_orders) THEN
        RAISE EXCEPTION 'FAIL: migration changed data on second run';
    END IF;
    RAISE NOTICE 'PASS: migration can be rerun without changing records';
END $$;
\echo MIGRATION TEST PASSED
