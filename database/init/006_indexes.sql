CREATE INDEX ix_events_catalog ON events(status,start_datetime) INCLUDE(title,venue_id);
CREATE INDEX ix_events_venue_date ON events(venue_id,start_datetime);
CREATE INDEX ix_tickets_available_event ON tickets(event_id,price) WHERE status='available';
CREATE INDEX ix_tickets_expiring ON tickets(reserved_until) WHERE status='reserved';
CREATE INDEX ix_orders_user_created ON orders(user_id,created_at DESC);
CREATE INDEX ix_payments_paid_at ON payments(paid_at) WHERE status='succeeded';
CREATE INDEX ix_reviews_event ON reviews(event_id,rating);
CREATE INDEX ix_audit_record ON audit_log(table_name,record_id,changed_at DESC);
CREATE INDEX ix_events_search ON events USING gin(to_tsvector('simple',title||' '||COALESCE(description,'')));

ANALYZE users; ANALYZE events; ANALYZE tickets; ANALYZE orders; ANALYZE payments;
