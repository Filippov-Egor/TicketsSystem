-- Реалистичный демонстрационный набор: более 7000 строк в операционных таблицах.
INSERT INTO users(email,password_hash,full_name,phone,role)
SELECT 'user'||g||'@example.test', crypt(gen_random_uuid()::text,gen_salt('bf',4)),
       'Пользователь '||g, '+7999'||lpad(g::text,7,'0'), CASE WHEN g<=5 THEN 'organizer' ELSE 'buyer' END
FROM generate_series(1,60) g;

INSERT INTO organizers(user_id,company_name,inn,contact_person)
SELECT g,'Организатор '||g,lpad((7700000000+g)::text,10,'0'),'Контакт '||g FROM generate_series(1,5) g;

INSERT INTO venues(name,address,city,capacity,description) VALUES
('Север Холл','Ленинградский проспект, 80','Москва',1000,'Большой концертный зал'),
('Театр на Неве','Невский проспект, 40','Санкт-Петербург',700,'Камерный театр'),
('Урал Арена','ул. Мира, 19','Екатеринбург',1200,'Многофункциональная арена'),
('Волга Центр','Кремлёвская ул., 3','Казань',900,'Городская площадка'),
('Сибирь Live','Красный проспект, 25','Новосибирск',800,'Концертное пространство');

INSERT INTO sections(venue_id,name,section_type)
SELECT v.venue_id, x.name, 'seated'
FROM venues v CROSS JOIN (VALUES('Партер'),('Амфитеатр'),('Балкон'),('VIP')) x(name);

INSERT INTO seats(section_id,row_number,seat_number)
SELECT s.section_id, ((g-1)/10+1)::text, ((g-1)%10+1)::text
FROM sections s CROSS JOIN generate_series(1,50) g;

INSERT INTO categories(name,description) VALUES
('Концерты','Живая музыка'),('Театр','Спектакли'),('Спорт','Спортивные события'),
('Выставки','Музеи и галереи'),('Детям','Семейные события'),('Фестивали','Городские фестивали');

INSERT INTO events(organizer_id,venue_id,title,description,start_datetime,end_datetime,status,age_rating)
SELECT (g-1)%5+1,(g-1)%5+1,
       (ARRAY['Большой концерт','Премьера спектакля','Финальный матч','Новая выставка','Семейный фестиваль'])[((g-1)%5)+1]||' #'||g,
       'Демонстрационное мероприятие с местами и билетами.',
       now()+(g||' days')::interval,now()+(g||' days')::interval+interval '3 hours','published',
       (ARRAY['0+','6+','12+','16+','18+'])[((g-1)%5)+1]
FROM generate_series(1,30) g;

INSERT INTO event_categories(event_id,category_id)
SELECT event_id,(event_id-1)%6+1 FROM events;

INSERT INTO event_sections(event_id,section_id,price)
SELECT e.event_id,s.section_id,
       800 + ((s.section_id-1)%4)*500 + e.event_id*25
FROM events e JOIN sections s ON s.venue_id=e.venue_id;

INSERT INTO tickets(event_id,event_section_id,seat_id,price)
SELECT es.event_id,es.event_section_id,se.seat_id,es.price
FROM event_sections es JOIN seats se ON se.section_id=es.section_id;

-- История продаж нужна для отчётов и оконных функций.
INSERT INTO orders(user_id,total_amount,status,created_at,updated_at)
SELECT 6+(g-1)%55,t.price,'paid',now()-(g||' days')::interval,now()-(g||' days')::interval
FROM generate_series(1,100) g JOIN tickets t ON t.ticket_id=g;

INSERT INTO order_tickets(order_id,ticket_id) SELECT g,g FROM generate_series(1,100) g;
UPDATE tickets SET status='sold',qr_code=encode(gen_random_bytes(20),'hex') WHERE ticket_id BETWEEN 1 AND 100;
INSERT INTO payments(order_id,amount,payment_system,transaction_id,status,paid_at)
SELECT o.order_id,o.total_amount,'demo','seed-'||o.order_id,'succeeded',o.created_at FROM orders o;

-- Отзывы только от пользователей, участвующих в тестовой истории заказов.
INSERT INTO reviews(user_id,event_id,rating,comment_text)
SELECT DISTINCT o.user_id,t.event_id,3+(o.order_id%3),'Отзыв на основе тестовой покупки'
FROM orders o JOIN order_tickets ot USING(order_id) JOIN tickets t USING(ticket_id)
ON CONFLICT DO NOTHING;
