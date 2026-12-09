-- 1. Каталог с многотабличным JOIN и агрегацией.
SELECT e.event_id,e.title,v.city,o.company_name,MIN(t.price) AS min_price,
       COUNT(*) FILTER(WHERE t.status='available') AS available_count
FROM events e JOIN venues v USING(venue_id) JOIN organizers o USING(organizer_id)
JOIN tickets t USING(event_id)
GROUP BY e.event_id,v.venue_id,o.organizer_id ORDER BY e.start_datetime;

-- 2. Организаторы с выручкой выше среднего (GROUP BY, HAVING, подзапрос).
SELECT o.organizer_id,o.company_name,SUM(t.price) AS revenue
FROM organizers o JOIN events e USING(organizer_id) JOIN tickets t USING(event_id)
JOIN order_tickets ot USING(ticket_id) JOIN payments p USING(order_id)
WHERE p.status='succeeded' AND ot.is_active
GROUP BY o.organizer_id
HAVING SUM(t.price) > (SELECT AVG(total_amount) FROM orders WHERE status='paid');

-- 3. Мероприятия без продаж (NOT EXISTS).
SELECT e.event_id,e.title FROM events e WHERE NOT EXISTS (
  SELECT 1 FROM tickets t JOIN order_tickets ot USING(ticket_id)
  JOIN orders o USING(order_id) WHERE t.event_id=e.event_id AND o.status='paid' AND ot.is_active);

-- 4. Воронка продаж в несколько этапов (CTE).
WITH ticket_stats AS (
 SELECT event_id,COUNT(*) total,COUNT(*) FILTER(WHERE status='sold') sold FROM tickets GROUP BY event_id
), review_stats AS (
 SELECT event_id,ROUND(AVG(rating),2) rating FROM reviews GROUP BY event_id
)
SELECT e.title,ts.total,ts.sold,ROUND(100.0*ts.sold/NULLIF(ts.total,0),2) conversion,rs.rating
FROM events e JOIN ticket_stats ts USING(event_id) LEFT JOIN review_stats rs USING(event_id)
ORDER BY conversion DESC;

-- 5. Накопительная выручка и сравнение с предыдущим днём (оконные функции).
WITH daily AS (
 SELECT paid_at::date AS sale_day,SUM(amount) AS revenue FROM payments WHERE status='succeeded' GROUP BY paid_at::date
)
SELECT sale_day,revenue,LAG(revenue) OVER(ORDER BY sale_day) previous_day,
       SUM(revenue) OVER(ORDER BY sale_day) cumulative_revenue
FROM daily ORDER BY sale_day;

-- 6. Рейтинг мероприятий внутри категории (RANK).
WITH sales AS (
 SELECT ec.category_id,e.event_id,e.title,COALESCE(SUM(t.price) FILTER (WHERE p.status='succeeded'),0) revenue
 FROM events e JOIN event_categories ec USING(event_id) LEFT JOIN tickets t USING(event_id)
 LEFT JOIN order_tickets ot ON ot.ticket_id=t.ticket_id AND ot.is_active LEFT JOIN payments p ON p.order_id=ot.order_id
 GROUP BY ec.category_id,e.event_id
)
SELECT c.name,s.*,RANK() OVER(PARTITION BY category_id ORDER BY revenue DESC) category_rank
FROM sales s JOIN categories c USING(category_id);

-- 7. Повторные покупатели и интервалы между заказами (ROW_NUMBER, LAG).
SELECT user_id,order_id,created_at,
       ROW_NUMBER() OVER(PARTITION BY user_id ORDER BY created_at) purchase_number,
       created_at-LAG(created_at) OVER(PARTITION BY user_id ORDER BY created_at) since_previous
FROM orders WHERE status='paid';

-- 8. Заполняемость секций и доля в выручке мероприятия (двухэтапный CTE, SUM OVER).
WITH section_sales AS (
 SELECT es.event_id,s.name,COUNT(t.ticket_id) total,
   COUNT(t.ticket_id) FILTER(WHERE t.status='sold') sold,
   COALESCE(SUM(t.price) FILTER(WHERE t.status='sold'),0) revenue
 FROM event_sections es JOIN sections s USING(section_id) JOIN tickets t USING(event_section_id)
 GROUP BY es.event_id,s.section_id
), calculated AS (
 SELECT *,ROUND(100.0*sold/NULLIF(total,0),2) occupancy,
   ROUND(100.0*revenue/NULLIF(SUM(revenue) OVER(PARTITION BY event_id),0),2) revenue_share
 FROM section_sales
)
SELECT * FROM calculated ORDER BY event_id,revenue DESC;
