-- Миграция 002: срок резервирования, версия билета, время изменения заказа.
-- Выполняется атомарно, в том числе при повторном запуске.
BEGIN;

ALTER TABLE tickets ADD COLUMN IF NOT EXISTS reserved_until TIMESTAMPTZ;
ALTER TABLE tickets ADD COLUMN IF NOT EXISTS version INTEGER NOT NULL DEFAULT 0;

-- В старой схеме срок резерва не хранился. Предоставляем старым
-- резервам новый 15-минутный срок, не меняя статус и состав заказов.
UPDATE tickets
SET reserved_until = CURRENT_TIMESTAMP + INTERVAL '15 minutes'
WHERE status = 'reserved' AND reserved_until IS NULL;

ALTER TABLE tickets DROP CONSTRAINT IF EXISTS tickets_reservation_state_check;
ALTER TABLE tickets ADD CONSTRAINT tickets_reservation_state_check CHECK (
    (status = 'reserved' AND reserved_until IS NOT NULL)
    OR (status <> 'reserved' AND reserved_until IS NULL)
);

-- Для старых заказов точное время последнего изменения неизвестно.
-- Используем created_at как исходное значение, не перезаписывая уже заданные даты.
ALTER TABLE orders ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ;
UPDATE orders SET updated_at = created_at WHERE updated_at IS NULL;
ALTER TABLE orders ALTER COLUMN updated_at SET DEFAULT CURRENT_TIMESTAMP;
ALTER TABLE orders ALTER COLUMN updated_at SET NOT NULL;

COMMIT;
