-- Códigos de alta, credenciales de los equipos y auditoría (D-43 y D-44).
-- De los secretos solo se guarda su SHA-256: aquí nunca llega un código ni una credencial.

CREATE TABLE enrollment_codes (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  uuid NOT NULL,
    device_id        uuid NOT NULL,
    code_hash        bytea NOT NULL UNIQUE CHECK (octet_length(code_hash) = 32),
    created_at       timestamptz NOT NULL DEFAULT now(),
    -- Lo fija la base de datos: ninguna cuenta tiene permiso para elegirlo.
    expires_at       timestamptz NOT NULL DEFAULT now() + interval '15 minutes',
    used_at          timestamptz,
    cancelled_at     timestamptz,
    CHECK (used_at IS NULL OR cancelled_at IS NULL),
    FOREIGN KEY (organization_id, device_id) REFERENCES devices (organization_id, id)
);
-- Un código abierto por equipo. Uno caducado sigue abierto: hay que cancelarlo antes de emitir otro.
CREATE UNIQUE INDEX enrollment_codes_open ON enrollment_codes (organization_id, device_id)
    WHERE used_at IS NULL AND cancelled_at IS NULL;

CREATE TABLE agent_credentials (
    id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  uuid NOT NULL,
    device_id        uuid NOT NULL,
    secret_hash      bytea NOT NULL UNIQUE CHECK (octet_length(secret_hash) = 32),
    created_at       timestamptz NOT NULL DEFAULT now(),
    revoked_at       timestamptz,
    FOREIGN KEY (organization_id, device_id) REFERENCES devices (organization_id, id)
);
CREATE UNIQUE INDEX agent_credentials_active ON agent_credentials (organization_id, device_id)
    WHERE revoked_at IS NULL;

CREATE TABLE audit_log (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    organization_id  uuid NOT NULL REFERENCES organizations (id),
    -- Sin clave foránea: la entrada se conserva aunque se borre la ficha.
    device_id        uuid,
    occurred_at      timestamptz NOT NULL DEFAULT clock_timestamp(),
    -- La cuenta que abrió la conexión, también dentro de las funciones de abajo.
    actor            text NOT NULL DEFAULT session_user,
    action           text NOT NULL CHECK (action IN
        ('organization.created', 'device.created', 'code.issued', 'device.enrolled', 'device.revoked')),
    CHECK ((device_id IS NULL) = (action = 'organization.created'))
);
CREATE INDEX audit_log_recent ON audit_log (organization_id, id DESC);

ALTER TABLE enrollment_codes ENABLE ROW LEVEL SECURITY;
ALTER TABLE enrollment_codes FORCE ROW LEVEL SECURITY;
ALTER TABLE agent_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_credentials FORCE ROW LEVEL SECURITY;
ALTER TABLE audit_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE audit_log FORCE ROW LEVEL SECURITY;

-- Nadie modifica ni borra la auditoría. Se retira también a la propietaria, para evitar errores.
REVOKE UPDATE, DELETE, TRUNCATE ON audit_log FROM kerass_owner;

-- Administración: lista todas las organizaciones, pero solo estas tres columnas aunque se añadan otras.
REVOKE SELECT ON organizations FROM kerass_admin;
GRANT SELECT (id, name, created_at) ON organizations TO kerass_admin;
CREATE POLICY admin_list ON organizations FOR SELECT TO kerass_admin USING (true);

-- installation_id solo lo fija el alta.
REVOKE INSERT, UPDATE ON devices FROM kerass_admin;
GRANT INSERT (id, organization_id, alias), UPDATE (alias) ON devices TO kerass_admin;

-- No puede leer los hashes, elegir la caducidad ni crear credenciales.
GRANT SELECT (id, organization_id, device_id, created_at, expires_at, used_at, cancelled_at),
      INSERT (organization_id, device_id, code_hash), UPDATE (cancelled_at) ON enrollment_codes TO kerass_admin;
GRANT SELECT (id, organization_id, device_id, created_at, revoked_at), UPDATE (revoked_at) ON agent_credentials TO kerass_admin;
GRANT SELECT, INSERT (organization_id, device_id, action) ON audit_log TO kerass_admin;

CREATE POLICY admin_read ON enrollment_codes FOR SELECT TO kerass_admin
    USING (organization_id = current_organization());
CREATE POLICY admin_add ON enrollment_codes FOR INSERT TO kerass_admin
    WITH CHECK (organization_id = current_organization());
-- Cancelar y revocar no tienen marcha atrás: la fila debe estar abierta antes y cerrada después.
CREATE POLICY admin_cancel ON enrollment_codes FOR UPDATE TO kerass_admin
    USING (organization_id = current_organization() AND used_at IS NULL AND cancelled_at IS NULL)
    WITH CHECK (organization_id = current_organization() AND cancelled_at IS NOT NULL);
CREATE POLICY admin_read ON agent_credentials FOR SELECT TO kerass_admin
    USING (organization_id = current_organization());
CREATE POLICY admin_revoke ON agent_credentials FOR UPDATE TO kerass_admin
    USING (organization_id = current_organization() AND revoked_at IS NULL)
    WITH CHECK (organization_id = current_organization() AND revoked_at IS NOT NULL);
CREATE POLICY admin_read ON audit_log FOR SELECT TO kerass_admin
    USING (organization_id = current_organization());
CREATE POLICY admin_add ON audit_log FOR INSERT TO kerass_admin
    WITH CHECK (organization_id = current_organization() AND action <> 'device.enrolled');

-- Las dos funciones actúan como la propietaria. Estas políticas la limitan al secreto presentado y a su equipo.
CREATE FUNCTION presented_hash() RETURNS bytea LANGUAGE sql STABLE
    RETURN decode(NULLIF(current_setting('kerass.presented_hash', true), ''), 'hex');

CREATE POLICY enroll_read ON enrollment_codes FOR SELECT TO kerass_owner
    USING (code_hash = presented_hash());
CREATE POLICY enroll_use ON enrollment_codes FOR UPDATE TO kerass_owner
    USING (code_hash = presented_hash());
CREATE POLICY enroll_read ON devices FOR SELECT TO kerass_owner
    USING (organization_id = current_organization() AND id = current_device());
CREATE POLICY enroll_link ON devices FOR UPDATE TO kerass_owner
    USING (organization_id = current_organization() AND id = current_device());
CREATE POLICY agent_read ON agent_credentials FOR SELECT TO kerass_owner
    USING (secret_hash = presented_hash() OR (organization_id = current_organization() AND device_id = current_device()));
CREATE POLICY enroll_revoke ON agent_credentials FOR UPDATE TO kerass_owner
    USING (organization_id = current_organization() AND device_id = current_device() AND revoked_at IS NULL)
    WITH CHECK (organization_id = current_organization() AND device_id = current_device() AND revoked_at IS NOT NULL);
CREATE POLICY enroll_add ON agent_credentials FOR INSERT TO kerass_owner
    WITH CHECK (organization_id = current_organization() AND device_id = current_device());
CREATE POLICY enroll_add ON audit_log FOR INSERT TO kerass_owner
    WITH CHECK (organization_id = current_organization() AND device_id = current_device() AND action = 'device.enrolled');

-- Canjea un código por una credencial. No devuelve ninguna fila si el código no sirve, sin decir por qué.
-- Si falla cualquier paso, el error deshace todo: ni se gasta el código ni cambia la credencial anterior.
-- STRICT: con un dato vacío no hace nada.
CREATE FUNCTION enroll_device(p_code_hash bytea, p_installation_id uuid, p_secret_hash bytea)
RETURNS TABLE (organization uuid, device uuid)
LANGUAGE plpgsql STRICT SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
    PERFORM set_config('kerass.presented_hash', encode(p_code_hash, 'hex'), true);
    SELECT organization_id, device_id INTO organization, device FROM enrollment_codes WHERE code_hash = p_code_hash;

    IF FOUND THEN
        PERFORM set_config('kerass.organization_id', organization::text, true),
                set_config('kerass.device_id', device::text, true);

        -- Primero la ficha: alta, emisión y revocación del mismo equipo se ponen en fila.
        PERFORM 1 FROM devices WHERE organization_id = organization AND id = device FOR UPDATE;

        -- Se comprueba después de esperar: mientras tanto pudo usarse, cancelarse o caducar.
        UPDATE enrollment_codes SET used_at = clock_timestamp()
            WHERE code_hash = p_code_hash AND used_at IS NULL AND cancelled_at IS NULL AND expires_at > clock_timestamp();

        IF FOUND THEN
            UPDATE devices SET installation_id = p_installation_id
                WHERE organization_id = organization AND id = device;
            UPDATE agent_credentials SET revoked_at = clock_timestamp()
                WHERE organization_id = organization AND device_id = device AND revoked_at IS NULL;
            INSERT INTO agent_credentials (organization_id, device_id, secret_hash)
                VALUES (organization, device, p_secret_hash);
            INSERT INTO audit_log (organization_id, device_id, action)
                VALUES (organization, device, 'device.enrolled');
            RETURN NEXT;
        END IF;
    END IF;

    -- Quien llama no debe heredar el contexto.
    PERFORM set_config('kerass.presented_hash', '', true),
            set_config('kerass.organization_id', '', true),
            set_config('kerass.device_id', '', true);
END
$$;

-- Dice de qué equipo es una credencial activa. No devuelve ninguna fila si no existe o está revocada.
CREATE FUNCTION authenticate_agent(p_secret_hash bytea)
RETURNS TABLE (organization uuid, device uuid)
LANGUAGE plpgsql STRICT SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
    PERFORM set_config('kerass.presented_hash', encode(p_secret_hash, 'hex'), true);
    SELECT organization_id, device_id INTO organization, device
        FROM agent_credentials WHERE secret_hash = p_secret_hash AND revoked_at IS NULL;
    IF FOUND THEN
        RETURN NEXT;
    END IF;
    PERFORM set_config('kerass.presented_hash', '', true);
END
$$;

-- PostgreSQL permite a todos ejecutar una función nueva: hay que retirarlo.
REVOKE EXECUTE ON FUNCTION presented_hash(), enroll_device(bytea, uuid, bytea), authenticate_agent(bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION enroll_device(bytea, uuid, bytea), authenticate_agent(bytea) TO kerass_api;
