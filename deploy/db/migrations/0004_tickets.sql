-- Encargos de tickets (bandeja de salida) y estado del envío (D-46).

CREATE TABLE tickets (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  uuid NOT NULL,
    device_id        uuid NOT NULL,
    -- Un encargo por incidencia, como máximo.
    incident_id      uuid NOT NULL UNIQUE,
    -- Va en el título: permite comprobar si el ticket ya se creó.
    reference        text NOT NULL UNIQUE CHECK (reference ~ '^KERASS-[0-9A-Z]{12}$'),
    -- El texto se fija al crear el encargo: repetir el envío manda lo mismo.
    title            text NOT NULL CHECK (char_length(title) BETWEEN 1 AND 200),
    description      text NOT NULL CHECK (char_length(description) BETWEEN 1 AND 2000),
    state            text NOT NULL DEFAULT 'pending' CHECK (state IN ('pending', 'sending', 'sent', 'failed', 'cancelled')),
    attempts         integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    -- Pudo crearse sin que llegara la respuesta: antes de repetirlo hay que buscarlo.
    uncertain        boolean NOT NULL DEFAULT false,
    next_attempt_at  timestamptz NOT NULL DEFAULT now(),
    -- Reserva del envío en curso. Si caduca, el proceso se interrumpió.
    lease_id         uuid,
    lease_until      timestamptz,
    last_error       text CHECK (last_error ~ '^[a-z_]{1,40}$'),
    external_id      text CHECK (char_length(external_id) BETWEEN 1 AND 40),
    -- Se encontraron varios tickets con esta referencia.
    duplicated       boolean NOT NULL DEFAULT false,
    created_at       timestamptz NOT NULL DEFAULT now(),
    sent_at          timestamptz,
    CHECK ((state = 'sending') = (lease_id IS NOT NULL)),
    CHECK ((lease_id IS NULL) = (lease_until IS NULL)),
    CHECK ((state = 'sent') = (sent_at IS NOT NULL)),
    CHECK ((state = 'sent') = (external_id IS NOT NULL)),
    CHECK (state <> 'cancelled' OR attempts = 0),
    FOREIGN KEY (organization_id, device_id, incident_id) REFERENCES incidents (organization_id, device_id, id)
);
CREATE INDEX tickets_queue ON tickets (organization_id, next_attempt_at) WHERE state IN ('pending', 'sending');
CREATE INDEX tickets_sent ON tickets (organization_id, sent_at) WHERE state = 'sent';

-- Estado del envío de cada organización. Se guarda para que reiniciar no lo olvide.
CREATE TABLE itsm_status (
    organization_id  uuid PRIMARY KEY REFERENCES organizations (id),
    failures         integer NOT NULL DEFAULT 0 CHECK (failures >= 0),
    -- Espera común a todos los encargos: sin conexión o demasiadas peticiones.
    wait_until       timestamptz,
    -- Detenido hasta que intervenga una persona.
    paused_at        timestamptz,
    pause_reason     text CHECK (pause_reason ~ '^[a-z_]{1,40}$'),
    last_success_at  timestamptz,
    CHECK ((paused_at IS NULL) = (pause_reason IS NULL))
);

ALTER TABLE tickets ENABLE ROW LEVEL SECURITY;
ALTER TABLE tickets FORCE ROW LEVEL SECURITY;
ALTER TABLE itsm_status ENABLE ROW LEVEL SECURITY;
ALTER TABLE itsm_status FORCE ROW LEVEL SECURITY;

-- API: al recibir un informe actúa como un equipo; al enviar, como la organización, sin equipo.
GRANT SELECT, INSERT (organization_id, device_id, incident_id, reference, title, description),
      UPDATE (state, attempts, uncertain, next_attempt_at, lease_id, lease_until, last_error, external_id, duplicated, sent_at)
    ON tickets TO kerass_api;
GRANT SELECT, INSERT (organization_id), UPDATE (failures, wait_until, paused_at, pause_reason, last_success_at) ON itsm_status TO kerass_api;

CREATE POLICY api_read ON tickets FOR SELECT TO kerass_api
    USING (organization_id = current_organization() AND (current_device() IS NULL OR device_id = current_device()));
CREATE POLICY api_order ON tickets FOR INSERT TO kerass_api
    WITH CHECK (organization_id = current_organization() AND device_id = current_device());
-- Lo enviado, fallido o cancelado ya no lo cambia la API.
CREATE POLICY api_send ON tickets FOR UPDATE TO kerass_api
    USING (organization_id = current_organization() AND (current_device() IS NULL OR device_id = current_device()) AND state IN ('pending', 'sending'))
    WITH CHECK (organization_id = current_organization() AND (current_device() IS NULL OR device_id = current_device()));
CREATE POLICY api_all ON itsm_status TO kerass_api
    USING (organization_id = current_organization() AND current_device() IS NULL)
    WITH CHECK (organization_id = current_organization() AND current_device() IS NULL);

-- Administración: consulta, repite un fallo, cancela lo que no se ha intentado y reanuda el envío.
GRANT SELECT, UPDATE (state, uncertain, next_attempt_at, last_error) ON tickets TO kerass_admin;
GRANT SELECT, UPDATE (failures, wait_until, paused_at, pause_reason) ON itsm_status TO kerass_admin;
CREATE POLICY admin_read ON tickets FOR SELECT TO kerass_admin
    USING (organization_id = current_organization());
CREATE POLICY admin_change ON tickets FOR UPDATE TO kerass_admin
    USING (organization_id = current_organization() AND (state = 'failed' OR (state = 'pending' AND attempts = 0)))
    -- Lo que se repite se busca siempre antes: "uncertain" obliga a ello.
    WITH CHECK (organization_id = current_organization() AND ((state = 'pending' AND uncertain) OR state = 'cancelled'));
CREATE POLICY admin_read ON itsm_status FOR SELECT TO kerass_admin
    USING (organization_id = current_organization());
CREATE POLICY admin_resume ON itsm_status FOR UPDATE TO kerass_admin
    USING (organization_id = current_organization())
    WITH CHECK (organization_id = current_organization() AND paused_at IS NULL);

ALTER TABLE audit_log DROP CONSTRAINT audit_log_action_check;
ALTER TABLE audit_log ADD CONSTRAINT audit_log_action_check CHECK (action IN
    ('organization.created', 'device.created', 'code.issued', 'device.enrolled', 'device.revoked',
     'incident.closed', 'ticket.retried', 'itsm.resumed'));
ALTER TABLE audit_log DROP CONSTRAINT audit_log_check;
ALTER TABLE audit_log ADD CONSTRAINT audit_log_check CHECK ((device_id IS NULL) = (action IN ('organization.created', 'itsm.resumed')));
