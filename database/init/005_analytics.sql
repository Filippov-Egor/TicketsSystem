CREATE OR REPLACE VIEW v_event_catalog AS
SELECT e.event_id,e.title,e.start_datetime,e.status,v.name AS venue,v.city,o.company_name,
       MIN(t.price) FILTER(WHERE t.status='available') AS min_price,
       COUNT(t.ticket_id) FILTER(WHERE t.status='available') AS available_tickets
FROM events e
JOIN venues v USING(venue_id)
JOIN organizers o USING(organizer_id)
LEFT JOIN tickets t USING(event_id)
GROUP BY e.event_id,v.venue_id,o.organizer_id;

CREATE OR REPLACE VIEW v_user_order_history AS
SELECT u.user_id,u.email,o.order_id,o.created_at,o.status,o.total_amount,
       COUNT(ot.ticket_id) AS ticket_count,STRING_AGG(DISTINCT e.title,', ') AS events
FROM users u JOIN orders o USING(user_id)
JOIN order_tickets ot USING(order_id)
JOIN tickets t USING(ticket_id)
JOIN events e USING(event_id)
GROUP BY u.user_id,o.order_id;

CREATE MATERIALIZED VIEW mv_event_sales_summary AS
WITH ticket_sales AS (
    SELECT event_id,COUNT(*) FILTER(WHERE status='sold') AS sold_tickets,
           COALESCE(SUM(price) FILTER(WHERE status='sold'),0) AS revenue
    FROM tickets GROUP BY event_id
), review_scores AS (
    SELECT event_id,ROUND(AVG(rating),2) AS average_rating
    FROM reviews GROUP BY event_id
)
SELECT e.event_id,e.title,COALESCE(ts.sold_tickets,0) AS sold_tickets,
       COALESCE(ts.revenue,0) AS revenue,rs.average_rating,
       RANK() OVER(ORDER BY COALESCE(ts.revenue,0) DESC) AS revenue_rank
FROM events e LEFT JOIN ticket_sales ts USING(event_id) LEFT JOIN review_scores rs USING(event_id);

CREATE UNIQUE INDEX ux_mv_event_sales_event ON mv_event_sales_summary(event_id);

CREATE OR REPLACE FUNCTION refresh_event_sales_summary()
RETURNS VOID LANGUAGE SQL AS $$ REFRESH MATERIALIZED VIEW CONCURRENTLY mv_event_sales_summary $$;
