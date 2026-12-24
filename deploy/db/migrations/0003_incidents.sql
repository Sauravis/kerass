-- Incidencias: problemas de cada equipo, con su seguimiento (D-46).

-- Lo último que se sabe de cada equipo. Su fila pone en orden los informes que llegan a la vez.
CREATE TABLE device_status (
    organization_id    uuid NOT NULL,
    device_id          uuid NOT NULL,
    -- Vacíos solo mientras se procesa el primer informe.
    last_report_id     uuid,
    -- Hora del informe o, si el reloj del equipo no es creíble, la de recepción.
    last_effective_at  timestamptz,
    overall_status     text CHECK (overall_status IN ('ok', 'warning', 'critical')),
    PRIMARY KEY (organization_id, device_id),
    FOREIGN KEY (organization_id, device_id) REFERENCES devices (organization_id, id)
);

CREATE TABLE incidents (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  uuid NOT NULL,
    device_id        uuid NOT NULL,
    rule             text NOT NULL CHECK (rule ~ '^[a-z_.]{1,60}$'),
    target           text NOT NULL CHECK (char_length(target) BETWEEN 1 AND 80),
    -- La del último informe que la señaló.
    severity         text NOT NULL CHECK (severity IN ('warning', 'critical')),
    opened_at        timestamptz NOT NULL,
    last_seen_at     timestamptz NOT NULL,
    -- Informes correctos seguidos. Con el segundo se cierra.
    healthy_reports  integer NOT NULL DEFAULT 0 CHECK (healthy_reports BETWEEN 0 AND 2),
    resolved_at      timestamptz,
    resolved_by      text CHECK (resolved_by IN ('reports', 'admin')),
    CHECK ((resolved_at IS NULL) = (resolved_by IS NULL)),
    UNIQUE (organization_id, device_id, id),
    FOREIGN KEY (organization_id, device_id) REFERENCES devices (organization_id, id)
);
-- Una sola abierta por equipo, regla y objeto.
CREATE UNIQUE INDEX incidents_open ON incidents (organization_id, device_id, rule, target) WHERE resolved_at IS NULL;
CREATE INDEX incidents_recent ON incidents (organization_id, opened_at DESC);

ALTER TABLE device_status ENABLE ROW LEVEL SECURITY;
ALTER TABLE device_status FORCE ROW LEVEL SECURITY;
ALTER TABLE incidents ENABLE ROW LEVEL SECURITY;
ALTER TABLE incidents FORCE ROW LEVEL SECURITY;

-- API: solo el equipo que envía. No reabre incidencias, no cambia su regla ni las borra.
GRANT SELECT, INSERT (organization_id, device_id), UPDATE (last_report_id, last_effective_at, overall_status)
    ON device_status TO kerass_api;
GRANT SELECT, INSERT (id, organization_id, device_id, rule, target, severity, opened_at, last_seen_at),
      UPDATE (severity, last_seen_at, healthy_reports, resolved_at, resolved_by) ON incidents TO kerass_api;

CREATE POLICY api_all ON device_status TO kerass_api
    USING (organization_id = current_organization() AND device_id = current_device())
    WITH CHECK (organization_id = current_organization() AND device_id = current_device());
CREATE POLICY api_read ON incidents FOR SELECT TO kerass_api
    USING (organization_id = current_organization() AND device_id = current_device());
CREATE POLICY api_open ON incidents FOR INSERT TO kerass_api
    WITH CHECK (organization_id = current_organization() AND device_id = current_device());
CREATE POLICY api_follow ON incidents FOR UPDATE TO kerass_api
    USING (organization_id = current_organization() AND device_id = current_device() AND resolved_at IS NULL)
    WITH CHECK (organization_id = current_organization() AND device_id = current_device() AND resolved_by IS DISTINCT FROM 'admin');

-- Administración: consulta y cierre a mano, sin marcha atrás.
GRANT SELECT ON device_status TO kerass_admin;
GRANT SELECT, UPDATE (resolved_at, resolved_by) ON incidents TO kerass_admin;
CREATE POLICY admin_read ON device_status FOR SELECT TO kerass_admin
    USING (organization_id = current_organization());
CREATE POLICY admin_read ON incidents FOR SELECT TO kerass_admin
    USING (organization_id = current_organization());
CREATE POLICY admin_close ON incidents FOR UPDATE TO kerass_admin
    USING (organization_id = current_organization() AND resolved_at IS NULL)
    WITH CHECK (organization_id = current_organization() AND resolved_by = 'admin');

-- Acciones nuevas de la auditoría. Las entradas anteriores no cambian.
ALTER TABLE audit_log DROP CONSTRAINT audit_log_action_check;
ALTER TABLE audit_log ADD CONSTRAINT audit_log_action_check CHECK (action IN
    ('organization.created', 'device.created', 'code.issued', 'device.enrolled', 'device.revoked', 'incident.closed'));
