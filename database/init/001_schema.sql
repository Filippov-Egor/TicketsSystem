CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE users (
    user_id       SERIAL PRIMARY KEY,
    email         VARCHAR(255) NOT NULL UNIQUE,
    password_hash VARCHAR(255) NOT NULL,
    full_name     VARCHAR(150) NOT NULL,
    phone         VARCHAR(20),
    role          VARCHAR(20) NOT NULL DEFAULT 'buyer' CHECK (role IN ('buyer','organizer','admin')),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    is_active     BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE organizers (
    organizer_id   SERIAL PRIMARY KEY,
    user_id        INTEGER NOT NULL UNIQUE REFERENCES users(user_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    company_name   VARCHAR(200) NOT NULL,
    inn            VARCHAR(12) CHECK (inn IS NULL OR inn ~ '^[0-9]{10}([0-9]{2})?$'),
    contact_person VARCHAR(150),
    rating         NUMERIC(3,2) NOT NULL DEFAULT 0.00 CHECK (rating BETWEEN 0 AND 5),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE venues (
    venue_id    SERIAL PRIMARY KEY,
    name        VARCHAR(200) NOT NULL,
    address     VARCHAR(300) NOT NULL,
    city        VARCHAR(100) NOT NULL,
    capacity    INTEGER CHECK (capacity IS NULL OR capacity > 0),
    description TEXT,
    UNIQUE (city, name)
);

CREATE TABLE sections (
    section_id   SERIAL PRIMARY KEY,
    venue_id     INTEGER NOT NULL REFERENCES venues(venue_id) ON UPDATE CASCADE ON DELETE CASCADE,
    name         VARCHAR(100) NOT NULL,
    section_type VARCHAR(50) NOT NULL DEFAULT 'seated' CHECK (section_type IN ('seated','general')),
    UNIQUE (venue_id, name)
);

CREATE TABLE seats (
    seat_id     SERIAL PRIMARY KEY,
    section_id  INTEGER NOT NULL REFERENCES sections(section_id) ON UPDATE CASCADE ON DELETE CASCADE,
    row_number  VARCHAR(10),
    seat_number VARCHAR(10) NOT NULL,
    UNIQUE NULLS NOT DISTINCT (section_id, row_number, seat_number)
);

CREATE TABLE categories (
    category_id SERIAL PRIMARY KEY,
    name        VARCHAR(100) NOT NULL UNIQUE,
    description TEXT
);

CREATE TABLE events (
    event_id       SERIAL PRIMARY KEY,
    organizer_id   INTEGER NOT NULL REFERENCES organizers(organizer_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    venue_id        INTEGER NOT NULL REFERENCES venues(venue_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    title           VARCHAR(250) NOT NULL,
    description     TEXT,
    start_datetime  TIMESTAMPTZ NOT NULL,
    end_datetime    TIMESTAMPTZ,
    status          VARCHAR(30) NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','published','cancelled','completed')),
    age_rating      VARCHAR(10),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (end_datetime IS NULL OR end_datetime > start_datetime)
);

CREATE TABLE event_sections (
    event_section_id SERIAL PRIMARY KEY,
    event_id         INTEGER NOT NULL REFERENCES events(event_id) ON UPDATE CASCADE ON DELETE CASCADE,
    section_id       INTEGER NOT NULL REFERENCES sections(section_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    price            NUMERIC(10,2) NOT NULL CHECK (price >= 0),
    UNIQUE (event_id, section_id)
);

CREATE TABLE tickets (
    ticket_id        SERIAL PRIMARY KEY,
    event_id         INTEGER NOT NULL REFERENCES events(event_id) ON UPDATE CASCADE ON DELETE CASCADE,
    event_section_id INTEGER REFERENCES event_sections(event_section_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    seat_id          INTEGER REFERENCES seats(seat_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    price            NUMERIC(10,2) NOT NULL CHECK (price >= 0),
    status           VARCHAR(20) NOT NULL DEFAULT 'available' CHECK (status IN ('available','reserved','sold','cancelled')),
    qr_code          VARCHAR(100) UNIQUE,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE NULLS NOT DISTINCT (event_id, seat_id)
);

CREATE TABLE orders (
    order_id     SERIAL PRIMARY KEY,
    user_id      INTEGER NOT NULL REFERENCES users(user_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    total_amount NUMERIC(12,2) NOT NULL CHECK (total_amount >= 0),
    status       VARCHAR(20) NOT NULL DEFAULT 'created' CHECK (status IN ('created','paid','cancelled','refunded')),
    created_at   TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE order_tickets (
    order_id  INTEGER NOT NULL REFERENCES orders(order_id) ON UPDATE CASCADE ON DELETE CASCADE,
    ticket_id INTEGER NOT NULL UNIQUE REFERENCES tickets(ticket_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    PRIMARY KEY (order_id, ticket_id)
);

CREATE TABLE payments (
    payment_id     SERIAL PRIMARY KEY,
    order_id       INTEGER NOT NULL UNIQUE REFERENCES orders(order_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    amount         NUMERIC(12,2) NOT NULL CHECK (amount > 0),
    payment_system VARCHAR(50) NOT NULL,
    transaction_id VARCHAR(100) NOT NULL UNIQUE,
    status         VARCHAR(20) NOT NULL CHECK (status IN ('pending','succeeded','failed','refunded')),
    paid_at        TIMESTAMPTZ
);

CREATE TABLE reviews (
    review_id    SERIAL PRIMARY KEY,
    user_id      INTEGER NOT NULL REFERENCES users(user_id) ON UPDATE CASCADE ON DELETE CASCADE,
    event_id     INTEGER NOT NULL REFERENCES events(event_id) ON UPDATE CASCADE ON DELETE CASCADE,
    rating       SMALLINT NOT NULL CHECK (rating BETWEEN 1 AND 5),
    comment_text TEXT,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (user_id, event_id)
);

CREATE TABLE event_categories (
    event_id    INTEGER NOT NULL REFERENCES events(event_id) ON UPDATE CASCADE ON DELETE CASCADE,
    category_id INTEGER NOT NULL REFERENCES categories(category_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    PRIMARY KEY (event_id, category_id)
);

CREATE TABLE audit_log (
    audit_id    BIGSERIAL PRIMARY KEY,
    table_name  TEXT NOT NULL,
    record_id   TEXT,
    operation   VARCHAR(10) NOT NULL CHECK (operation IN ('INSERT','UPDATE','DELETE')),
    changed_at  TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    changed_by  TEXT NOT NULL DEFAULT CURRENT_USER,
    old_data    JSONB,
    new_data    JSONB
);

COMMENT ON TABLE audit_log IS 'Журнал существенных изменений пользователей, мероприятий, заказов и платежей.';
