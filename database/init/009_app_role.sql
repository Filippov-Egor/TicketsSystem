\set ON_ERROR_STOP on
\getenv app_password POSTGRES_PASSWORD
BEGIN;
SELECT 'CREATE ROLE tickets_runtime LOGIN' WHERE NOT EXISTS (
    SELECT FROM pg_roles WHERE rolname = 'tickets_runtime'
) \gexec
ALTER ROLE tickets_runtime PASSWORD :'app_password';
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO tickets_runtime;
GRANT SELECT ON users, organizers, venues, sections, seats, categories, events,
    event_sections, tickets, orders, order_tickets, payments, reviews, event_categories,
    mv_event_sales_summary TO tickets_runtime;
GRANT INSERT ON users, organizers, venues, categories, events, event_sections,
    tickets, event_categories, orders, order_tickets, payments, reviews, audit_log TO tickets_runtime;
GRANT UPDATE ON venues, categories, events, tickets, orders, order_tickets, reviews TO tickets_runtime;
GRANT DELETE ON venues, categories, events, event_categories TO tickets_runtime;
GRANT USAGE ON SEQUENCE users_user_id_seq, organizers_organizer_id_seq, venues_venue_id_seq,
    categories_category_id_seq, events_event_id_seq, event_sections_event_section_id_seq,
    tickets_ticket_id_seq, orders_order_id_seq, payments_payment_id_seq,
    reviews_review_id_seq, audit_log_audit_id_seq TO tickets_runtime;
REVOKE EXECUTE ON FUNCTION import_event_batch(text,jsonb), refresh_event_sales_summary() FROM PUBLIC;
COMMIT;
