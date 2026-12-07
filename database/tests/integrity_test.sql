\set ON_ERROR_STOP on
BEGIN;
DO $$
DECLARE uid integer; org integer; v1 integer; v2 integer; s1 integer; s2 integer;
        seat1 integer; seat2 integer; e1 integer; e2 integer; es1 integer; es2 integer;
        tid integer; bad boolean; tag text := 'integrity-' || gen_random_uuid()::text;
BEGIN
    INSERT INTO users(email,password_hash,full_name,role) VALUES(tag||'@example.test','test','Integrity','organizer') RETURNING user_id INTO uid;
    INSERT INTO organizers(user_id,company_name) VALUES(uid,tag) RETURNING organizer_id INTO org;
    INSERT INTO venues(name,address,city,capacity) VALUES(tag||'-a','Test','Test',100) RETURNING venue_id INTO v1;
    INSERT INTO venues(name,address,city,capacity) VALUES(tag||'-b','Test','Test',100) RETURNING venue_id INTO v2;
    INSERT INTO sections(venue_id,name) VALUES(v1,'A') RETURNING section_id INTO s1;
    INSERT INTO sections(venue_id,name) VALUES(v2,'B') RETURNING section_id INTO s2;
    INSERT INTO seats(section_id,row_number,seat_number) VALUES(s1,'1','1') RETURNING seat_id INTO seat1;
    INSERT INTO seats(section_id,row_number,seat_number) VALUES(s2,'1','1') RETURNING seat_id INTO seat2;
    INSERT INTO events(organizer_id,venue_id,title,start_datetime) VALUES(org,v1,tag||'-a',now()+interval '1 day') RETURNING event_id INTO e1;
    INSERT INTO events(organizer_id,venue_id,title,start_datetime) VALUES(org,v2,tag||'-b',now()+interval '1 day') RETURNING event_id INTO e2;
    INSERT INTO event_sections(event_id,section_id,price) VALUES(e1,s1,100) RETURNING event_section_id INTO es1;
    INSERT INTO event_sections(event_id,section_id,price) VALUES(e2,s2,100) RETURNING event_section_id INTO es2;
    INSERT INTO tickets(event_id,event_section_id,seat_id,price) VALUES(e1,es1,seat1,100) RETURNING ticket_id INTO tid;

    bad:=false;
    BEGIN INSERT INTO users(email,password_hash,full_name) VALUES(tag||'@example.test','x','Duplicate'); EXCEPTION WHEN unique_violation THEN bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'UNIQUE failed'; END IF;
    bad:=false;
    BEGIN INSERT INTO users(email,password_hash,full_name) VALUES(NULL,'x','Null'); EXCEPTION WHEN not_null_violation THEN bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'NOT NULL failed'; END IF;
    bad:=false;
    BEGIN INSERT INTO orders(user_id,total_amount) VALUES(-1,100); EXCEPTION WHEN foreign_key_violation THEN bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'FK failed'; END IF;
    bad:=false;
    BEGIN UPDATE tickets SET price=-1 WHERE ticket_id=tid; EXCEPTION WHEN check_violation THEN bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'Price CHECK failed'; END IF;
    bad:=false;
    BEGIN UPDATE tickets SET status='reserved' WHERE ticket_id=tid; EXCEPTION WHEN check_violation THEN bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'Reservation CHECK failed'; END IF;
    bad:=false;
    BEGIN INSERT INTO tickets(event_id,event_section_id,seat_id,price) VALUES(e1,es1,seat1,100); EXCEPTION WHEN unique_violation THEN bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'Seat uniqueness failed'; END IF;
    bad:=false;
    BEGIN
        DELETE FROM venues WHERE venue_id=v1;
    EXCEPTION WHEN foreign_key_violation OR restrict_violation THEN
        bad:=true;
    END;
    IF NOT bad THEN RAISE EXCEPTION 'ON DELETE RESTRICT failed'; END IF;
    RAISE NOTICE 'PASS: UNIQUE, NOT NULL, FK, CHECK, seat uniqueness, RESTRICT';

    bad:=false;
    BEGIN INSERT INTO event_sections(event_id,section_id,price) VALUES(e1,s2,100); EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE '%другой площадке%' THEN RAISE; END IF; bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'Venue trigger failed'; END IF;
    bad:=false;
    BEGIN UPDATE tickets SET event_section_id=NULL WHERE ticket_id=tid; EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE '%должна быть указана%' THEN RAISE; END IF; bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'Missing section accepted'; END IF;
    bad:=false;
    BEGIN UPDATE tickets SET event_section_id=es2 WHERE ticket_id=tid; EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE '%разным мероприятиям%' THEN RAISE; END IF; bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'Wrong event accepted'; END IF;
    bad:=false;
    BEGIN UPDATE tickets SET seat_id=seat2 WHERE ticket_id=tid; EXCEPTION WHEN raise_exception THEN IF SQLERRM NOT LIKE '%не принадлежит%' THEN RAISE; END IF; bad:=true; END;
    IF NOT bad THEN RAISE EXCEPTION 'Wrong seat accepted'; END IF;
    IF NOT EXISTS(SELECT 1 FROM tickets WHERE ticket_id=tid AND event_section_id=es1 AND seat_id=seat1 AND price=100 AND status='available') THEN RAISE EXCEPTION 'Failed operations changed ticket'; END IF;
    RAISE NOTICE 'PASS: cross-table venue, event, section and seat validation';

    UPDATE users SET full_name='Integrity changed' WHERE user_id=uid;
    UPDATE events SET title=tag||'-changed' WHERE event_id=e2;
    DELETE FROM event_sections WHERE event_section_id=es2;
    DELETE FROM events WHERE event_id=e2;
    IF NOT EXISTS(SELECT 1 FROM audit_log WHERE table_name='users' AND record_id=uid::text AND operation='INSERT' AND old_data IS NULL AND new_data->>'full_name'='Integrity' AND NOT(new_data ? 'password_hash'))
    OR NOT EXISTS(SELECT 1 FROM audit_log WHERE table_name='users' AND record_id=uid::text AND operation='UPDATE' AND old_data->>'full_name'='Integrity' AND new_data->>'full_name'='Integrity changed' AND NOT(old_data ? 'password_hash') AND NOT(new_data ? 'password_hash'))
    OR NOT EXISTS(SELECT 1 FROM audit_log WHERE table_name='events' AND record_id=e2::text AND operation='INSERT' AND changed_at IS NOT NULL)
    OR NOT EXISTS(SELECT 1 FROM audit_log WHERE table_name='events' AND record_id=e2::text AND operation='UPDATE' AND old_data->>'title'=tag||'-b' AND new_data->>'title'=tag||'-changed')
    OR NOT EXISTS(SELECT 1 FROM audit_log WHERE table_name='events' AND record_id=e2::text AND operation='DELETE' AND old_data->>'title'=tag||'-changed' AND new_data IS NULL) THEN RAISE EXCEPTION 'Audit failed'; END IF;
    RAISE NOTICE 'PASS: users/events audit INSERT, UPDATE, DELETE and redaction';
END $$;
ROLLBACK;
\echo INTEGRITY TEST PASSED
