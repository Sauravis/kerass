-- Organizaciones, equipos e informes, con aislamiento por filas (D-42).
-- Una migración aplicada no se modifica: los cambios van en un archivo nuevo.

CREATE TABLE organizations (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name        text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 100),
    created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE devices (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  uuid NOT NULL REFERENCES organizations (id),
    -- Describe el puesto ("Recepción 2"), no a la persona.
    alias            text NOT NULL CHECK (char_length(alias) BETWEEN 1 AND 100),
    -- Vacío hasta el alta del agente.
    installation_id  uuid,
    created_at       timestamptz NOT NULL DEFAULT now(),
    UNIQUE (organization_id, id),
    UNIQUE (organization_id, installation_id)
);

CREATE TABLE reports (
    organization_id  uuid NOT NULL,
    device_id        uuid NOT NULL,
    report_id        uuid NOT NULL,
    -- SHA-256 de los bytes recibidos: distingue un reenvío de un conflicto.
    content_hash     bytea NOT NULL CHECK (octet_length(content_hash) = 32),
    schema_version   text NOT NULL,
    collected_at     timestamptz NOT NULL,
    received_at      timestamptz NOT NULL DEFAULT now(),
    overall_status   text NOT NULL CHECK (overall_status IN ('ok', 'warning', 'critical')),
    -- El informe completo. Quedará vacío al caducar el contenido; el resto de la fila dura más.
    body             jsonb CHECK (jsonb_typeof(body) = 'object'),
    PRIMARY KEY (organization_id, device_id, report_id),
    -- Incluye la organización: un informe no puede apuntar a un equipo de otra.
    FOREIGN KEY (organization_id, device_id) REFERENCES devices (organization_id, id)
);

CREATE INDEX reports_recent ON reports (organization_id, device_id, received_at DESC);

-- Quién pregunta. Se indica en cada transacción; si falta, el valor es NULL y no se ve ninguna fila.
CREATE FUNCTION current_organization() RETURNS uuid LANGUAGE sql STABLE
    RETURN NULLIF(current_setting('kerass.organization_id', true), '')::uuid;
CREATE FUNCTION current_device() RETURNS uuid LANGUAGE sql STABLE
    RETURN NULLIF(current_setting('kerass.device_id', true), '')::uuid;

-- FORCE: también se aplica a la propietaria de las tablas.
ALTER TABLE organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE organizations FORCE ROW LEVEL SECURITY;
ALTER TABLE devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE devices FORCE ROW LEVEL SECURITY;
ALTER TABLE reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE reports FORCE ROW LEVEL SECURITY;

-- API: su equipo y sus informes. No puede modificar ni borrar, ni elegir la hora de recepción.
GRANT SELECT ON devices, reports TO kerass_api;
GRANT INSERT (organization_id, device_id, report_id, content_hash, schema_version, collected_at, overall_status, body)
    ON reports TO kerass_api;

CREATE POLICY api_read ON devices FOR SELECT TO kerass_api
    USING (organization_id = current_organization() AND id = current_device());
CREATE POLICY api_read ON reports FOR SELECT TO kerass_api
    USING (organization_id = current_organization() AND device_id = current_device());
CREATE POLICY api_add ON reports FOR INSERT TO kerass_api
    WITH CHECK (organization_id = current_organization() AND device_id = current_device());

-- Administración: solo la organización indicada. De un informe puede vaciar el contenido o borrarlo, no cambiarlo.
GRANT SELECT, INSERT, UPDATE (name) ON organizations TO kerass_admin;
GRANT SELECT, INSERT, UPDATE (alias, installation_id), DELETE ON devices TO kerass_admin;
GRANT SELECT, UPDATE (body), DELETE ON reports TO kerass_admin;

CREATE POLICY admin_all ON organizations TO kerass_admin
    USING (id = current_organization()) WITH CHECK (id = current_organization());
CREATE POLICY admin_all ON devices TO kerass_admin
    USING (organization_id = current_organization()) WITH CHECK (organization_id = current_organization());
CREATE POLICY admin_read ON reports FOR SELECT TO kerass_admin
    USING (organization_id = current_organization());
CREATE POLICY admin_empty ON reports FOR UPDATE TO kerass_admin
    USING (organization_id = current_organization())
    WITH CHECK (organization_id = current_organization() AND body IS NULL);
CREATE POLICY admin_delete ON reports FOR DELETE TO kerass_admin
    USING (organization_id = current_organization());
