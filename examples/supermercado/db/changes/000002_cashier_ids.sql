--liquibase formatted sql
--changeset zigma:000002_cashier_ids
--comment: concurrent server assigned IDs, preserving existing rows

CREATE SEQUENCE carritos_id_seq AS BIGINT OWNED BY carritos.id;
SELECT setval('carritos_id_seq', GREATEST(COALESCE(MAX(id), 1), 1), EXISTS (SELECT 1 FROM carritos WHERE id >= 1)) FROM carritos;

CREATE SEQUENCE tickets_id_seq AS BIGINT OWNED BY tickets.id;
SELECT setval('tickets_id_seq', GREATEST(COALESCE(MAX(id), 1), 1), EXISTS (SELECT 1 FROM tickets WHERE id >= 1)) FROM tickets;
