-- Conservación de los datos (D-54). Los plazos los impone la base: la herramienta solo pide borrar lo que ya ha vencido.

-- En un solo lugar: los usan las políticas y la herramienta.
CREATE FUNCTION report_content_kept() RETURNS interval LANGUAGE sql IMMUTABLE RETURN interval '7 days';
CREATE FUNCTION report_kept() RETURNS interval LANGUAGE sql IMMUTABLE RETURN interval '30 days';
CREATE FUNCTION audit_kept() RETURNS interval LANGUAGE sql IMMUTABLE RETURN interval '1 year';

-- Un informe que no fija el último estado de su equipo. Si no se sabe cuál es el último, no se toca ninguno.
-- Cuenta la hora de recepción: la del equipo puede estar mal.
DROP POLICY admin_empty ON reports;
CREATE POLICY admin_empty ON reports FOR UPDATE TO kerass_admin
    USING (organization_id = current_organization() AND received_at < now() - report_content_kept()
        AND EXISTS (SELECT 1 FROM device_status s WHERE s.organization_id = reports.organization_id AND s.device_id = reports.device_id AND s.last_report_id <> reports.report_id))
    WITH CHECK (organization_id = current_organization() AND body IS NULL);
DROP POLICY admin_delete ON reports;
CREATE POLICY admin_delete ON reports FOR DELETE TO kerass_admin
    USING (organization_id = current_organization() AND received_at < now() - report_kept()
        AND EXISTS (SELECT 1 FROM device_status s WHERE s.organization_id = reports.organization_id AND s.device_id = reports.device_id AND s.last_report_id <> reports.report_id));

-- Única excepción a la auditoría inmutable: borrar lo que supera un año. Lo reciente sigue sin poder cambiarse ni borrarse.
GRANT DELETE ON audit_log TO kerass_admin;
CREATE POLICY admin_expire ON audit_log FOR DELETE TO kerass_admin
    USING (organization_id = current_organization() AND occurred_at < now() - audit_kept());

ALTER TABLE audit_log DROP CONSTRAINT audit_log_action_check;
ALTER TABLE audit_log ADD CONSTRAINT audit_log_action_check CHECK (action IN
    ('organization.created', 'device.created', 'code.issued', 'device.enrolled', 'device.revoked',
     'incident.closed', 'ticket.retried', 'ticket.released', 'itsm.resumed', 'itsm.paused', 'data.cleaned'));
ALTER TABLE audit_log DROP CONSTRAINT audit_log_check;
ALTER TABLE audit_log ADD CONSTRAINT audit_log_check CHECK ((device_id IS NULL) = (action IN ('organization.created', 'itsm.resumed', 'itsm.paused', 'data.cleaned')));
