-- El envío de tickets empieza en pausa y solo lo reanuda una persona. Lo acumulado se revisa antes de enviarse (D-48).

-- Desde cuándo se envía sin revisar. Vacío: nunca se ha reanudado.
ALTER TABLE itsm_status ADD COLUMN resumed_at timestamptz;
ALTER TABLE itsm_status ALTER COLUMN paused_at SET DEFAULT now(), ALTER COLUMN pause_reason SET DEFAULT 'initial';

-- Las organizaciones que ya enviaban también quedan en pausa. Con FORCE, la propietaria no vería ninguna fila.
ALTER TABLE itsm_status NO FORCE ROW LEVEL SECURITY;
UPDATE itsm_status SET paused_at = now(), pause_reason = 'initial' WHERE paused_at IS NULL;
ALTER TABLE itsm_status FORCE ROW LEVEL SECURITY;

-- La API puede detener el envío, pero no reanudarlo, aunque tenga un error.
CREATE FUNCTION keep_itsm_paused() RETURNS trigger LANGUAGE plpgsql SET search_path = pg_catalog, public, pg_temp AS $$
BEGIN
    IF current_user = 'kerass_api' AND OLD.paused_at IS NOT NULL AND NEW.paused_at IS NULL THEN
        RAISE EXCEPTION 'Solo la administración puede reanudar el envío.' USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER keep_itsm_paused BEFORE UPDATE ON itsm_status FOR EACH ROW EXECUTE FUNCTION keep_itsm_paused();

GRANT INSERT (organization_id), UPDATE (resumed_at) ON itsm_status TO kerass_admin;
DROP POLICY admin_resume ON itsm_status;
CREATE POLICY admin_start ON itsm_status FOR INSERT TO kerass_admin
    WITH CHECK (organization_id = current_organization());
CREATE POLICY admin_switch ON itsm_status FOR UPDATE TO kerass_admin
    USING (organization_id = current_organization())
    WITH CHECK (organization_id = current_organization() AND ((paused_at IS NULL AND resumed_at IS NOT NULL) OR pause_reason = 'manual'));

-- Encargos revisados por una persona. Un encargo anterior a la última reanudación solo se envía si está aquí.
ALTER TABLE tickets ADD UNIQUE (organization_id, id);
CREATE TABLE ticket_releases (
    ticket_id        uuid PRIMARY KEY,
    organization_id  uuid NOT NULL,
    released_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
    FOREIGN KEY (organization_id, ticket_id) REFERENCES tickets (organization_id, id)
);
ALTER TABLE ticket_releases ENABLE ROW LEVEL SECURITY;
ALTER TABLE ticket_releases FORCE ROW LEVEL SECURITY;
GRANT SELECT ON ticket_releases TO kerass_api;
GRANT SELECT, INSERT (organization_id, ticket_id) ON ticket_releases TO kerass_admin;
CREATE POLICY api_read ON ticket_releases FOR SELECT TO kerass_api
    USING (organization_id = current_organization() AND current_device() IS NULL);
CREATE POLICY admin_read ON ticket_releases FOR SELECT TO kerass_admin
    USING (organization_id = current_organization());
CREATE POLICY admin_release ON ticket_releases FOR INSERT TO kerass_admin
    WITH CHECK (organization_id = current_organization());

ALTER TABLE audit_log DROP CONSTRAINT audit_log_action_check;
ALTER TABLE audit_log ADD CONSTRAINT audit_log_action_check CHECK (action IN
    ('organization.created', 'device.created', 'code.issued', 'device.enrolled', 'device.revoked',
     'incident.closed', 'ticket.retried', 'ticket.released', 'itsm.resumed', 'itsm.paused'));
ALTER TABLE audit_log DROP CONSTRAINT audit_log_check;
ALTER TABLE audit_log ADD CONSTRAINT audit_log_check CHECK ((device_id IS NULL) = (action IN ('organization.created', 'itsm.resumed', 'itsm.paused')));
